# frozen_string_literal: true

require "httpx"
require_relative "../../config/openhab_dev"

#
# Rest interface for openHAB
#
module Rest
  module_function

  def rules
    client.get("/rest/rules")
  end

  def items
    client.get("/rest/items").raise_for_status.json
  end

  def set_item_state(name, state)
    client.put("/rest/items/#{name}/state", headers: { "Content-Type" => "text/plain" }, body: state).raise_for_status
  end

  def delete_item(name)
    client.delete("/rest/items/#{name}").raise_for_status
  end

  def delete_rule(uid)
    response = client.delete("/rest/rules/#{uid}")
    # openHAB can unload a file-backed rule before the cleanup request reaches it.
    return response if response.is_a?(HTTPX::Response) && response.status == 404

    response.raise_for_status
  end

  def add_item(item:)
    client.put("/rest/items/#{item.name}", json: { type: item.type, name: item.name }).raise_for_status
    set_item_state(item.name, "UNDEF")
  end

  def client
    @client ||= HTTPX.plugin(:persistent)
                     .plugin(:basic_auth)
                     .basic_auth("foo", "foo")
                     .with(origin: "http://127.0.0.1:#{OpenHABDev.http_port}")
  end
  private_class_method :client
end
