fn main() {
    // Keep the CLI/core build independent of Node-API. Only configure N-API
    // linking metadata for the optional addon target.
    if std::env::var_os("CARGO_FEATURE_NAPI").is_some() {
        napi_build::setup();
    }
}
