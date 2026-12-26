defmodule GoodBones.Application do
  use Application

  @impl true
  def start(_type, _args) do
    GoodBones.Mailer.validate_config!()
    GoodBonesWeb.ClientIP.configure!()

    children =
      [
        GoodBones.Repo,
        GoodBones.Vault,
        {DNSCluster, query: Application.get_env(:good_bones, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: GoodBones.PubSub},
        {GoodBones.Knob.Cache, enabled: Application.get_env(:good_bones, :knob_cache, true)},
        {Oban, Application.fetch_env!(:good_bones, Oban)},
        GoodBonesWeb.Endpoint
      ] ++ kickoff()

    Supervisor.start_link(children, strategy: :one_for_one, name: GoodBones.Supervisor)
  end

  @impl true
  def config_change(changed, _new, removed) do
    GoodBonesWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp kickoff do
    if Application.get_env(:good_bones, :kickoff, true) do
      [{Task, &GoodBones.Recurring.kickoff/0}]
    else
      []
    end
  end
end
