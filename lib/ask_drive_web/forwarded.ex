defmodule AskDriveWeb.Forwarded do
  @moduledoc """
  Whether a request was relayed by a proxy: it carries a forwarding header. A connection
  from this machine (loopback) is only "this machine" without one — with a tunnel or nginx
  running on the server, every request from outside also comes from 127.0.0.1.
  """
  import Plug.Conn

  @headers ~w(x-forwarded-for cf-connecting-ip forwarded x-real-ip)

  def relayed?(conn), do: Enum.any?(@headers, &(get_req_header(conn, &1) != []))
end
