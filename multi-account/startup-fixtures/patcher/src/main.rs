#[allow(dead_code)]
#[path = "../../../../rust-core/src/container.rs"]
mod container;
fn main() {
 let args: Vec<_> = std::env::args().collect();
 assert_eq!(args.len(), 3);
 let raw = std::fs::read(&args[1]).expect("read fixture");
 let patched = container::patch_main_executable(raw).expect("native guest transformation");
 std::fs::write(&args[2], patched).expect("write fixture");
}
