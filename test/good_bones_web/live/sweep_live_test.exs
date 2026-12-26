defmodule GoodBonesWeb.SweepLiveTest do
  use GoodBones.DataCase, async: false

  import GoodBones.AccountFixtures
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  alias GoodBones.SweepExpiredKeys

  @endpoint GoodBonesWeb.Endpoint

  test "sample keys expire, and a sweep removes their rows" do
    {:ok, view, _html} = live(signed_in_conn(user(admin: true)), "/admin/sweep")
    assert has_element?(view, "a[href='/admin/knobs']", "Runtime settings")
    assert has_element?(view, "#sample-result", ":error")

    view |> element("#add") |> render_click()
    assert has_element?(view, "#sample-result", ~s({:ok, %{"n" => 1}}))
    assert has_element?(view, "#live", "5")
    Repo.query!("UPDATE binary_kv SET expires_at = now()")
    send(view.pid, :refresh)
    assert has_element?(view, "#sample-result", ":error")
    assert has_element?(view, "#live", "0")
    assert has_element?(view, "#expired", "5")
    view |> element("#sweep") |> render_click()
    Oban.drain_queue(queue: :maintenance)
    send(view.pid, :refresh)
    assert has_element?(view, "#expired", "0")
    assert has_element?(view, "#sample-result", ":error")
  end

  test "the example never shows other stored values" do
    GoodBones.BinaryKV.put("sample:1", %{"n" => 1, "extra" => "unrelated data"})
    {:ok, view, html} = live(signed_in_conn(user(admin: true)), "/admin/sweep")
    assert has_element?(view, "#sample-result", "Other value hidden")
    refute html =~ "unrelated data"
  end

  test "a connected browser can queue a sweep and wake the same job after it snoozes" do
    {:ok, view, _html} = live(signed_in_conn(user(admin: true)), "/admin/sweep")
    assert has_element?(view, "#empty")

    view |> element("#sweep") |> render_click()
    view |> element("#sweep") |> render_click()

    assert [job] = Repo.all_by(Oban.Job, queue: "maintenance")
    assert job.worker == Oban.Worker.to_string(SweepExpiredKeys)
    assert has_element?(view, "#job-#{job.id} [data-state=available]")

    assert %{snoozed: 1, failure: 0} = Oban.drain_queue(queue: :maintenance)
    send(view.pid, :refresh)
    assert has_element?(view, "#job-#{job.id} [data-state=scheduled]")
    view |> element("#sweep") |> render_click()

    assert [%{id: id, state: "available", meta: %{"snoozed" => 1}}] =
             Repo.all_by(Oban.Job, queue: "maintenance")

    assert id == job.id
  end
end
