use std::env;
use std::fs;
use std::path::{Path, PathBuf};

fn main() {
    println!("cargo::rerun-if-env-changed=ARKCLASH_QUICKJS");
    let src_dir = PathBuf::from(env::var_os("ARKCLASH_QUICKJS").expect("use the root Makefile"));
    println!("cargo::rerun-if-changed={}", src_dir.display());

    let out_dir = PathBuf::from(env::var("OUT_DIR").expect("missing OUT_DIR"));
    let target = env::var("TARGET").expect("missing TARGET");
    let target_os = env::var("CARGO_CFG_TARGET_OS").expect("missing CARGO_CFG_TARGET_OS");

    // 64 位 Linux（glibc/musl）与 OHOS 的 LP64 C ABI 对 QuickJS 头文件完全一致。
    let binding_name = match target.as_str() {
        "aarch64-unknown-linux-ohos"
        | "x86_64-unknown-linux-ohos"
        | "aarch64-unknown-linux-musl"
        | "x86_64-unknown-linux-musl"
        | "aarch64-unknown-linux-gnu"
        | "x86_64-unknown-linux-gnu" => "unix-lp64",
        "aarch64-apple-darwin" | "x86_64-apple-darwin" => "darwin-lp64",
        other => panic!("unsupported rquickjs-sys target in ArkClash: {other}"),
    };
    fs::write(
        out_dir.join("bindings.rs"),
        format!("macro_rules! bindings_env {{ (\"TARGET\") => {{ \"{binding_name}\" }}; }}\n"),
    )
    .expect("write bindings selector");

    let sources = ["libregexp.c", "libunicode.c", "quickjs.c", "dtoa.c"];
    let mut build = cc::Build::new();
    build
        .include(&src_dir)
        .define("_GNU_SOURCE", None)
        .flag("-fvisibility=hidden")
        .flag_if_supported("-Wno-implicit-const-int-float-conversion")
        .extra_warnings(false);

    #[cfg(feature = "disable-assertions")]
    build.define("NDEBUG", None);

    for src in &sources {
        let path: PathBuf = Path::new(&src_dir).join(src);
        build.file(path);
    }

    build.compile("libquickjs.a");

    if target_os == "linux" {
        println!("cargo::rustc-link-lib=m");
        let has_atomic64 = env::var("CARGO_CFG_TARGET_HAS_ATOMIC")
            .map(|v| v.split(',').any(|s| s == "64"))
            .unwrap_or(false);
        if !has_atomic64 {
            println!("cargo::rustc-link-lib=atomic");
        }
    }
}
