# Keep the builder on the exact versions in .tool-versions. mix.exs sets minimum versions.
# Both stages use the same Debian release.
ARG BUILDER=hexpm/elixir:1.19.7-erlang-27.3.4.21-debian-trixie-20261218-slim
ARG RUNNER=debian:trixie-20261218-slim

FROM ${BUILDER} AS builder
WORKDIR /app
ENV MIX_ENV=prod LANG=C.UTF-8
RUN apt-get update \
  && apt-get install -y --no-install-recommends build-essential ca-certificates git \
  && mix local.hex --force && mix local.rebar --force

COPY mix.exs mix.lock ./
RUN mix deps.get --only prod
COPY config/config.exs config/prod.exs config/
RUN mix deps.compile

COPY assets assets
COPY lib lib
COPY priv priv
RUN mix compile --warnings-as-errors && mix assets.deploy

COPY config/runtime.exs config/
COPY rel rel
RUN mix release

FROM ${RUNNER}
WORKDIR /app
ENV LANG=C.UTF-8
RUN apt-get update \
  && apt-get install -y --no-install-recommends ca-certificates libncurses6 libstdc++6 openssl \
  && rm -rf /var/lib/apt/lists/*
RUN useradd --uid 10001 --no-create-home app && chown app /app
COPY --from=builder --chown=app /app/_build/prod/rel/good_bones ./
USER 10001
CMD ["/app/bin/good_bones", "start"]
