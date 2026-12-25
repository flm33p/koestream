use std::env;
use std::path::PathBuf;

fn main() {
    let target_os = env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    if target_os != "windows" {
        return;
    }

    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let repo_root = manifest_dir.join("..").join("..").join("..");

    let audio_cpp = repo_root.join("native/audio/koestream_audio.cpp");
    let vdec_cpp = repo_root.join("native/video/koestream_video_decoder.cpp");
    let vcam_cpp = repo_root.join("native/virtual_cam/koestream_vcam.cpp");

    for src in [&audio_cpp, &vdec_cpp, &vcam_cpp] {
        println!("cargo:rerun-if-changed={}", src.display());
    }

    #[cfg(target_os = "windows")]
    {
        let mut build = cc::Build::new();
        build
            .cpp(true)
            .flag_if_supported("/std:c++17")
            .flag_if_supported("/EHsc")
            .define("NOMINMAX", None)
            .file(&audio_cpp)
            .file(&vdec_cpp)
            .file(&vcam_cpp);
        build.compile("koestream_native_win");
    }

    for lib in [
        "ole32", "mfplat", "mfuuid", "advapi32", "shell32", "winmm", "user32",
    ] {
        println!("cargo:rustc-link-lib={lib}");
    }
}
