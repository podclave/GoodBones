defmodule NativeExample.MixProject do
  use Mix.Project

  def project do
    [
      app: :native_example,
      version: "0.1.0",
      elixir: "~> 1.19",
      deps: [{:rustler, "~> 0.38.0", runtime: false}]
    ]
  end
end
