//! Reads a PoI script on stdin, runs graph-node's ProofOfIndexing, prints digests.
use std::collections::HashMap;
use std::io::BufRead;
use std::str::FromStr;

use graph::blockchain::BlockPtr;
use graph::components::subgraph::{
    ProofOfIndexing, ProofOfIndexingEvent, ProofOfIndexingFinisher, ProofOfIndexingVersion,
};
use graph::data::store::{Id, Value, scalar};
use graph::data::value::Word;
use graph::prelude::{DeploymentHash, alloy::primitives::{Address, B256}};
use graph::schema::InputSchema;
use graph::slog::{Discard, Logger, o};

const SCHEMA: &str = "
type Transfer @entity(immutable: true) { id: Bytes!, from: Bytes!, to: Bytes!, value: BigInt!, blockNumber: BigInt!, blockTimestamp: BigInt!, transactionHash: Bytes! }
type Thing @entity { id: String!, s: String, i: Int, b: Boolean, big: BigInt, raw: Bytes, nothing: String, val: Int, key: String, null: String }
";

fn value(spec: &str) -> Value {
    let (tag, text) = spec.split_at(2);
    match tag {
        "b:" => Value::Bytes(scalar::Bytes::from_str(text).unwrap()),
        "i:" => Value::BigInt(scalar::BigInt::from_str(text).unwrap()),
        "s:" => Value::String(text.to_owned()),
        "I:" => Value::Int(text.parse().unwrap()),
        "t:" => Value::Bool(text == "1"),
        "n:" => Value::Null,
        _ => panic!("bad value tag"),
    }
}

fn main() {
    let id = DeploymentHash::new("QmOracle").unwrap();
    let schema = InputSchema::parse_latest(SCHEMA, id).unwrap();
    let logger = Logger::root(Discard, o!());
    let version = ProofOfIndexingVersion::Fast;
    let mut db: HashMap<Id, Vec<u8>> = HashMap::new();
    let mut block = 0i32;
    let mut poi: Option<ProofOfIndexing> = None;
    let mut region = String::new();
    for line in std::io::stdin().lock().lines() {
        let line = line.unwrap();
        let parts: Vec<&str> = line.split_whitespace().collect();
        let Some(&cmd) = parts.first() else { continue };
        match cmd {
            "reset" => db.clear(),
            "region" => region = parts[1].to_owned(),
            "block" => {
                block = parts[1].parse().unwrap();
                poi = Some(ProofOfIndexing::new(block, version));
            }
            "handler" => poi.as_mut().unwrap().start_handler(&region),
            "error" => poi.as_mut().unwrap().write_deterministic_error(&logger, &region),
            "remove" => poi.as_mut().unwrap().write(
                &logger,
                &region,
                &ProofOfIndexingEvent::RemoveEntity { entity_type: parts[1], id: parts[2] },
            ),
            "set" => {
                let fields: HashMap<Word, Value> = parts[3..]
                    .iter()
                    .map(|kv| kv.split_once('=').unwrap())
                    .map(|(k, v)| (Word::from(k), value(v)))
                    .collect();
                let data = schema.make_entity(fields).unwrap();
                poi.as_mut().unwrap().write(
                    &logger,
                    &region,
                    &ProofOfIndexingEvent::SetEntity { entity_type: parts[1], id: parts[2], data: &data },
                );
            }
            "end" => {
                let mut streams: Vec<_> = poi.take().unwrap().take().into_iter().collect();
                streams.sort_by_key(|(name, _)| name.to_string());
                for (name, stream) in streams {
                    let next = stream.pause(db.get(&name).map(|v| &v[..]));
                    println!("poi {block} {name} {}", hex::encode(&next));
                    db.insert(name, next);
                }
            }
            "final" => {
                let hash = B256::from_str(parts[2]).unwrap();
                let indexer = (parts[3] != "-").then(|| Address::from_str(parts[3]).unwrap());
                let ptr = BlockPtr::from((hash, block as u64));
                let deployment = DeploymentHash::new(parts[1]).unwrap();
                let mut fin = ProofOfIndexingFinisher::new(&ptr, &deployment, &indexer, version);
                for (name, bytes) in &db {
                    fin.add_causality_region(name, bytes);
                }
                println!("public {}", hex::encode(fin.finish()));
            }
            _ => panic!("unknown command {cmd}"),
        }
    }
}
