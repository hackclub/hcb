# frozen_string_literal: true

# == Schema Information
#
# Table name: admin_mcp_resource_subscriptions
#
#  id            :bigint           not null, primary key
#  expires_at    :datetime         not null
#  fingerprint   :string           not null
#  session_key   :string           not null
#  uri           :string           not null
#  connection_id :bigint           not null
#
# Indexes
#
#  idx_on_connection_id_session_key_uri_d277100a94  (connection_id,session_key,uri) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (connection_id => admin_mcp_connections.id)
#
module AdminMcp
  class ResourceSubscription < ApplicationRecord
    belongs_to :connection, inverse_of: :resource_subscriptions

    MAX_PER_CONNECTION = 20
    TTL = 24.hours

    scope :unexpired, -> { where(expires_at: Time.current..) }

    def self.subscribe!(uri, context:, session_key:)
      fingerprint = Resources.fingerprint(uri, context:)
      connection = context.connection
      connection.with_lock do
        raise MCP::Server::ResourceNotFoundError, uri if connection.revoked_at?

        subscriptions = connection.resource_subscriptions
        subscriptions.where(expires_at: ...Time.current).delete_all
        subscription = subscriptions.find_or_initialize_by(session_key:, uri:)
        if subscription.new_record? && subscriptions.count >= MAX_PER_CONNECTION
          raise MCP::Server::RequestHandlerError.new(
            "Too many resource subscriptions for this connection", { uri: }, error_type: :invalid_params,
                                                                             error_data: { error: "invalid_argument", hint: "Too many resource subscriptions for this connection" }
          )
        end

        subscription.fingerprint = fingerprint if subscription.new_record?
        subscription.update!(expires_at: TTL.from_now)
      end
    end

    def self.unsubscribe!(uri, context:, session_key:)
      subscriptions = context.connection.resource_subscriptions.where(session_key:, uri:)
      Resources.snapshot(uri, context:) if subscriptions.delete_all.zero?
    end

    def changed?(context)
      current = Resources.fingerprint(uri, context:)
      current != fingerprint && self.class.where(id:, fingerprint:).unexpired.update_all(fingerprint: current).positive?
    rescue MCP::Server::ResourceNotFoundError
      destroy!
      false
    end

  end
end
