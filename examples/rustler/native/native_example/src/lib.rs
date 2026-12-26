use rustler::Binary;

#[rustler::nif]
fn bit_distance(left: Binary, right: Binary) -> Option<u64> {
    if left.len() != right.len() {
        return None;
    }

    let bytes = left.iter().zip(right.iter());
    Some(bytes.map(|(a, b)| u64::from((a ^ b).count_ones())).sum())
}

rustler::init!("Elixir.NativeExample");
