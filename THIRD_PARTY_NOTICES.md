# Third-party notices

Third-party material keeps its original license. The project’s
[0BSD license](LICENSE) covers Podclave LLC’s own work.

## Phoenix

Parts of the [schema](priv/templates/phx.gen.schema/schema.ex.eex) and
[migration](priv/templates/phx.gen.schema/migration.exs.eex) templates,
[core components](lib/good_bones_web/components/core_components.ex),
[layouts](lib/good_bones_web/components/layouts.ex) and other web and test
scaffolding adapt Phoenix templates. Those portions remain under the
[Phoenix MIT license](https://github.com/phoenixframework/phoenix/blob/v1.8.19/LICENSE.md).
Include the following notice when distributing copies or substantial portions
of that material.

```text
# MIT License

Copyright (c) 2014 Chris McCord

Permission is hereby granted, free of charge, to any person obtaining
a copy of this software and associated documentation files (the
"Software"), to deal in the Software without restriction, including
without limitation the rights to use, copy, modify, merge, publish,
distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to
the following conditions:

The above copyright notice and this permission notice shall be
included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

## Dependencies

The [Elixir dependencies](mix.lock), including browser libraries bundled
when you build the assets, and the optional [Rustler example’s Elixir](examples/rustler/mix.lock)
and [Rust](examples/rustler/native/native_example/Cargo.lock) dependencies
keep their own licenses. When distributing a build, include any notices
required by the versions you ship.

[Oban Web](https://hex.pm/packages/oban_web) and
[Oban Met](https://hex.pm/packages/oban_met) are public Hex dependencies.
Both use the [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0)
(Copyright 2025 The Oban Team). When you distribute them, include their
`LICENSE.txt` files and keep the notices for the bundled browser assets.
