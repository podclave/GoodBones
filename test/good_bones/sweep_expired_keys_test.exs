defmodule GoodBones.SweepExpiredKeysTest do
  use GoodBones.DataCase, async: true

  alias GoodBones.{BinaryKV, SweepExpiredKeys}

  test "one job removes at most 250 expired rows, then a later job finishes cleanup" do
    BinaryKV.put("live", "a", ttl: 600)
    BinaryKV.put("permanent", "b")

    Repo.query!("""
    INSERT INTO binary_kv (key, value, expires_at)
    SELECT 'old:' || i, 'x', statement_timestamp() - i * interval '1 second'
    FROM generate_series(1, 251) AS i
    """)

    assert {:snooze, 60} = SweepExpiredKeys.perform(%Oban.Job{})
    assert keys() == ["live", "old:1", "permanent"]

    assert {:snooze, 60} = SweepExpiredKeys.perform(%Oban.Job{})
    assert {:snooze, 60} = SweepExpiredKeys.perform(%Oban.Job{})
    assert keys() == ["live", "permanent"]
  end

  defp keys, do: Repo.query!("SELECT key FROM binary_kv ORDER BY key").rows |> List.flatten()
end
