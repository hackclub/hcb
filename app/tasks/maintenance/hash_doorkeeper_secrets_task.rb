# frozen_string_literal: true

module Maintenance
  # One-time backfill for `hash_token_secrets` / `hash_application_secrets`.
  # Doorkeeper only upgrades a plaintext token, grant or device code when it is
  # next used, and never upgrades application secrets, so this hashes every
  # value still stored in plaintext. Run once per model, after deploying
  # hashing (with `fallback: :plain`) and before removing the fallback. Safe to
  # re-run.
  class HashDoorkeeperSecretsTask < MaintenanceTasks::Task
    # No generator has ever produced a bare 64-char hex value (current tokens
    # are urlsafe base64, legacy ApiTokens are `hcb_` + hex), so one can only
    # be a SHA256 digest.
    HASHED = /\A\h{64}\z/

    ATTRIBUTES = {
      "ApiToken"                                          => %i[token refresh_token],
      "Doorkeeper::AccessGrant"                           => %i[token],
      "Doorkeeper::DeviceAuthorizationGrant::DeviceGrant" => %i[device_code],
      "Doorkeeper::Application"                           => %i[secret],
    }.freeze

    attribute :model, :string
    validates :model, inclusion: { in: ATTRIBUTES.keys }

    def collection
      # ApiToken's secrets are Lockbox-encrypted, so they can only be checked
      # in Ruby. The other tables store them in plain columns.
      return model_class.all unless attributes_to_hash.all? { |attr| model_class.column_names.include?(attr.to_s) }

      conditions = attributes_to_hash.map do |attr|
        "#{model_class.connection.quote_column_name(attr)} !~ '^[0-9a-f]{64}$'"
      end
      model_class.where(conditions.join(" OR "))
    end

    def process(record)
      changes = attributes_to_hash
                .index_with { |attr| record.public_send(attr) }
                .reject { |_, value| value.blank? || value.match?(HASHED) }
                .transform_values { |value| Doorkeeper::SecretStoring::Sha256Hash.transform_secret(value) }
      return if changes.empty?

      record.assign_attributes(changes)
      # `save!` rather than `update_columns` so Lockbox writes the ciphertext
      # and blind index. Some existing applications fail validations added
      # since they were created.
      record.save!(validate: false, touch: false)
    end

    private

    def model_class = model.constantize

    def attributes_to_hash = ATTRIBUTES.fetch(model)

  end
end
