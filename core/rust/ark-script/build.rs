use std::env;
use std::path::{Path, PathBuf};

fn main() {
    let source = Path::new("csrc");
    println!("cargo::rerun-if-env-changed=ARKCLASH_QUICKJS");
    let quickjs = PathBuf::from(env::var_os("ARKCLASH_QUICKJS").expect("use the root Makefile"));
    println!("cargo::rerun-if-changed={}", quickjs.display());
    println!("cargo::rerun-if-changed={}/bridge.h", source.display());
    let mut build = cc::Build::new();
    let bridge = source.join("bridge.c");
    println!("cargo::rerun-if-changed={}", bridge.display());
    build
        .file(bridge)
        .include(quickjs)
        .define("_GNU_SOURCE", None)
        .define("SCRIPT_STEP_LIMIT", "1000000")
        .flag("-fvisibility=hidden")
        .opt_level(2)
        .extra_warnings(false)
        .compile("ark_script");
    if env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("linux") {
        println!("cargo::rustc-link-lib=m");
    }
}
