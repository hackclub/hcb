# frozen_string_literal: true

# Expo's push service, which delivers notifications to HCB Mobile.
# https://docs.expo.dev/push-notifications/sending-notifications/
module ExpoPushService
  DEVICE_NOT_REGISTERED = "DeviceNotRegistered"

  # Returns a push ticket: { "status" => "ok", "id" => "…" } or { "status" => "error", "message" => "…", "details" => { "error" => "…" } }
  def self.send_message(message)
    conn.post("send", message).body.fetch("data")
  end

  # Whether Apple or Google took the message. Expo has the answer a while after sending, and keeps it for a day.
  # Returns nil if there's no receipt for this ticket.
  def self.receipt(ticket_id)
    conn.post("getReceipts", { ids: [ticket_id] }).body.fetch("data")[ticket_id]
  end

  def self.conn
    Faraday.new(url: "https://exp.host/--/api/v2/push/", request: { open_timeout: 5, timeout: 15 }) do |f|
      f.request :json
      f.response :raise_error
      f.response :json
    end
  end
  private_class_method :conn
end
