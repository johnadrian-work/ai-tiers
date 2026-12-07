use std::process::Command;

#[test]
fn missing_or_empty_url_has_clear_error() {
    for value in [None, Some("")] {
        for args in [
            vec!["search", "test"],
            vec!["remember", "This regression memory has at least forty characters."],
            vec!["note", "add", "test"],
            vec!["note", "list"],
            vec!["note", "done", "1"],
        ] {
            let mut command = Command::new(env!("CARGO_BIN_EXE_aix"));
            command.args(&args).env_remove("AI_MEMORY_API_URL").env_remove("CUGET_API_URL").env("AI_MEMORY_API_KEY", "test");
            if let Some(url) = value {
                command.env("AI_MEMORY_API_URL", url);
            }
            let output = command.output().unwrap();
            assert!(!output.status.success());
            let error = String::from_utf8_lossy(&output.stderr);
            assert!(error.contains("AI_MEMORY_API_URL is not set"), "{args:?}: {error}");
        }
    }
}

#[test]
fn doctor_skips_unconfigured_memory_api() {
    let output = Command::new(env!("CARGO_BIN_EXE_aix"))
        .arg("doctor").env_remove("AI_MEMORY_API_URL").env_remove("CUGET_API_URL").output().unwrap();
    assert!(String::from_utf8_lossy(&output.stdout)
        .contains("SKIP memory API: AI_MEMORY_API_URL is not configured"));
}

#[test]
fn primary_and_deprecated_configuration() {
    for (primary, fallback, expected) in [
        (None, Some("http://127.0.0.1:1/legacy"), "/legacy/memory/search"),
        (Some(""), Some("http://127.0.0.1:1/legacy"), "/legacy/memory/search"),
        (Some("http://127.0.0.1:1/primary"), Some("http://127.0.0.1:1/legacy"), "/primary/memory/search"),
    ] {
        let mut command = Command::new(env!("CARGO_BIN_EXE_aix"));
        command.args(["search", "test"])
            .env_remove("AI_MEMORY_API_URL").env_remove("CUGET_API_URL")
            .env_remove("AI_MEMORY_API_KEY").env("CUGET_API_KEY", "fallback-test");
        if let Some(value) = primary { command.env("AI_MEMORY_API_URL", value); }
        if let Some(value) = fallback { command.env("CUGET_API_URL", value); }
        let output = command.output().unwrap();
        let error = String::from_utf8_lossy(&output.stderr);
        assert!(error.contains(expected), "{error}");
        assert!(!error.contains("fallback-test"), "{error}");
    }
}

#[test]
fn key_precedence_and_deprecated_fallback_reach_server() {
    use std::io::{Read, Write};
    use std::net::TcpListener;
    for (primary, expected) in [(None, "legacy-key"), (Some(""), "legacy-key"), (Some("primary-key"), "primary-key")] {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let address = listener.local_addr().unwrap();
        let server = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            stream.set_read_timeout(Some(std::time::Duration::from_secs(5))).unwrap();
            let mut request = Vec::new();
            let mut byte = [0];
            while !request.ends_with(b"\r\n\r\n") {
                stream.read_exact(&mut byte).unwrap();
                request.push(byte[0]);
            }
            stream.write_all(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 14\r\nConnection: close\r\n\r\n{\"results\":[]}").unwrap();
            String::from_utf8(request).unwrap()
        });
        let mut command = Command::new(env!("CARGO_BIN_EXE_aix"));
        command.args(["recent"]).env("AI_MEMORY_API_URL", format!("http://{address}/"))
            .env_remove("AI_MEMORY_API_KEY").env("CUGET_API_KEY", "legacy-key");
        if let Some(value) = primary { command.env("AI_MEMORY_API_KEY", value); }
        let output = command.output().unwrap();
        assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
        let request = server.join().unwrap().to_lowercase();
        assert!(request.starts_with("get /memory/recent?"), "{request}");
        assert!(request.contains(&format!("x-api-key: {expected}\r\n")), "{request}");
    }
}
