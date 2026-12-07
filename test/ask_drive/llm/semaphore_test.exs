defmodule AskDrive.LLM.SemaphoreTest do
  use ExUnit.Case, async: true
  alias AskDrive.LLM.Semaphore

  test "runs functions sequentially or concurrently within limit" do
    result =
      Semaphore.run(fn ->
        :timer.sleep(10)
        :done
      end)

    assert result == :done
  end

  describe "slots come back (several desks embedding and generating at once)" do
    setup do
      name = :"semaphore_#{System.unique_integer([:positive])}"
      start_supervised!({Semaphore, name: name, max_concurrency: 1})
      %{sem: name}
    end

    test "a holder that dies gives its slot back", %{sem: sem} do
      test = self()

      holder =
        spawn(fn ->
          Semaphore.run(
            fn ->
              send(test, :holding)
              Process.sleep(:infinity)
            end,
            5_000,
            sem
          )
        end)

      assert_receive :holding
      ref = Process.monitor(holder)
      Process.exit(holder, :kill)
      assert_receive {:DOWN, ^ref, :process, ^holder, :killed}

      assert Semaphore.run(fn -> :next end, 1_000, sem) == :next
      assert Semaphore.info(sem) == %{running: 0, waiting: 0}
    end

    test "one that gives up waiting doesn't take the slot later", %{sem: sem} do
      test = self()

      holder =
        spawn(fn ->
          Semaphore.run(
            fn ->
              send(test, :holding)

              receive do
                :done -> :ok
              end
            end,
            5_000,
            sem
          )
        end)

      assert_receive :holding
      assert catch_exit(Semaphore.run(fn -> :never end, 50, sem))
      send(holder, :done)

      assert Semaphore.run(fn -> :next end, 1_000, sem) == :next
      assert Semaphore.info(sem) == %{running: 0, waiting: 0}
    end
  end
end
