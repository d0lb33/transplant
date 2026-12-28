// Oodle blocks from stdin to stdout, for Transplant's search for shaders (tools/unreal_archives.py).
// In: u32 packed size, u32 size, the packed bytes; repeated. Out: u32 size (0: it could not be read), the bytes.
use std::io::{Read, Write};
fn main() {
    std::panic::set_hook(Box::new(|_| {}));
    let (mut i, mut o) = (std::io::BufReader::with_capacity(1 << 20, std::io::stdin().lock()), std::io::BufWriter::with_capacity(1 << 20, std::io::stdout().lock()));
    let mut h = [0u8; 8];
    while i.read_exact(&mut h).is_ok() {
        let n = u32::from_le_bytes(h[..4].try_into().unwrap()) as usize; let m = u32::from_le_bytes(h[4..].try_into().unwrap()) as usize;
        if n > 256 << 20 || m > 256 << 20 { return; }
        let mut a = vec![0u8; n]; if i.read_exact(&mut a).is_err() { return; }
        let r = std::panic::catch_unwind(move || { let mut b = vec![0u8; m]; let mut x = oozextract::Extractor::new(); match x.read_from_slice(&a, &mut b) { Ok(k) if k == m => Some(b), _ => None } }).ok().flatten();
        match r { Some(b) => { o.write_all(&(m as u32).to_le_bytes()).unwrap(); o.write_all(&b).unwrap(); } None => o.write_all(&0u32.to_le_bytes()).unwrap() }
        if i.buffer().is_empty() { o.flush().unwrap(); }
    }
}
