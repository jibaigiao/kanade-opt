fn main() {
    println!("cargo:rerun-if-env-changed=KANADE_UPDATE_REPO");
    println!("cargo:rerun-if-env-changed=KANADE_UPDATE_PUBLIC_KEY");
}
