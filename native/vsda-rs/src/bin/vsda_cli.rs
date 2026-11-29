//! Kleines CLI zum Abgleich mit dem Original (`vsda.node` / `vsda_bg.wasm`).
//!
//! ```text
//! vsda-cli create <original>            -> Nachricht (base64, 44 Zeichen)
//! vsda-cli sign <message>               -> Signatur (47 Zeichen)
//! vsda-cli validate <signature> <msg>   -> ok | error
//! ```

use vsda::{create_new_message, sign, validate};

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let result = match args.get(1).map(String::as_str) {
        Some("create") => match args.get(2) {
            Some(original) => create_new_message(original),
            None => usage(),
        },
        Some("sign") => match args.get(2) {
            Some(message) => sign(message),
            None => usage(),
        },
        Some("validate") => match (args.get(2), args.get(3)) {
            (Some(sig), Some(msg)) => {
                if validate(sig, msg) {
                    "ok".to_string()
                } else {
                    "error".to_string()
                }
            }
            _ => usage(),
        },
        _ => usage(),
    };
    println!("{}", result);
}

fn usage() -> String {
    "usage: vsda-cli create <original> | sign <message> | validate <signature> <message>".to_string()
}
