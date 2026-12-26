# Rust inside Elixir

An optional, separate Mix project. GoodBones does not build or load it.

When profiling shows that one function accounts for most of the CPU time,
Rustler is an excellent option. Write that function in Rust and call it
directly from Elixir. It runs inside the same VM, with little call overhead
and no extra service to run. Keep the interface small because a native
crash can stop the VM.

Install Rust 1.91 or later from [rustup.rs](https://rustup.rs) and a C linker, then
run:

```sh
cd examples/rustler
mix deps.get
mix test
```

The [Elixir module](lib/native_example.ex) declares the function and the
[Rust crate](native/native_example/src/lib.rs) implements it. Mix compiles both. The
[tests](test/native_example_test.exs) prove that the call reaches Rust and gives the
same result as Elixir.

To use this in your application:

1. Add `{:rustler, "~> 0.38.0", runtime: false}` to `mix.exs`, then run
   `mix deps.get` and `mix rustler.new`.
2. Move one small, pure function. Pass it plain data, and keep database access and
   side effects in Elixir.
3. Keep the Elixir version in a test, as here, to compare the results.
4. For calls that can take more than about a millisecond, use
   `#[rustler::nif(schedule = "DirtyCpu")]`.

The build machine needs Rust. The compiled library goes into `priv`, so the release
includes it and the server does not need Rust. See the
[Rustler guide](https://hexdocs.pm/rustler).
