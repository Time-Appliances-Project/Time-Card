fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("windows") {
        cc::Build::new()
            .file("src/transport/host_ptm.c")
            .compile("host_ptm");
        println!("cargo:rerun-if-changed=src/transport/host_ptm.c");
        println!("cargo:rustc-link-lib=setupapi");
        println!("cargo:rustc-link-lib=cfgmgr32");
        let gnu = std::env::var("CARGO_CFG_TARGET_ENV").as_deref() == Ok("gnu");
        let mut timenic = cc::Build::new();
        timenic
            .cpp(true)
            .std("c++17")
            .define("_WIN32_WINNT", "0x0a00")
            .define("NTDDI_VERSION", "0x0a00000b")
            .file("src/nic/windows.cpp");
        if gnu {
            let compiler = timenic.get_compiler();
            for library in ["libstdc++.a", "libwinpthread.a"] {
                let result = compiler
                    .to_command()
                    .arg(format!("-print-file-name={library}"))
                    .output()
                    .expect("query MinGW runtime library");
                let output = String::from_utf8(result.stdout).expect("MinGW runtime path");
                let path = std::path::Path::new(output.trim());
                assert!(
                    result.status.success() && path.is_file(),
                    "Missing MinGW runtime {library}"
                );
                println!(
                    "cargo:rustc-link-search=native={}",
                    path.parent().unwrap().display()
                );
            }
            timenic.cpp_link_stdlib_static(true);
            println!("cargo:rustc-link-arg=-static-libgcc");
        }
        timenic.compile("ispcs_timenic");
        if gnu {
            println!("cargo:rustc-link-lib=static=winpthread");
        }
        println!("cargo:rerun-if-changed=src/nic/windows.cpp");
        println!("cargo:rerun-if-changed=../bench/ptp-wire.hpp");
        println!("cargo:rustc-link-lib=iphlpapi");
        println!("cargo:rustc-link-lib=ws2_32");
    }
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux") {
        cc::Build::new().file("src/transport/linux/ncm_control.c").compile("ispcs_ncm_control");
        println!("cargo:rerun-if-changed=src/transport/linux/ncm_control.c");
        cc::Build::new()
            .file("src/transport/linux/rawmidi.c")
            .compile("ispcs_rawmidi");
        println!("cargo:rerun-if-changed=src/transport/linux/rawmidi.c");
        for (library, source, name) in [
            ("libpulse-simple", "transport/linux/audio.c", "ispcs_audio"),
        ] {
            let library = pkg_config::Config::new()
                .probe(library)
                .expect("Linux desktop development library missing");
            let source = format!("src/{}", source);
            let mut build = cc::Build::new();
            build.file(&source);
            for path in library.include_paths {
                build.include(path);
            }
            build.compile(name);
            println!("cargo:rerun-if-changed={source}");
        }
    }
    tauri_build::build()
}
