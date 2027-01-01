# frozen_string_literal: true

# One row of the events feed: something changed, go and fetch it. It never
# holds a copy of the record, so what a reader learns is decided when they
# fetch it.
class ApiEvent < ApplicationRecord
  include Hashid::Rails
  include PublicIdentifiable

  set_public_id_prefix :evt

  RETENTION = 30.days
  AUDIENCES = %w[readers managers user staff].freeze

  belongs_to :event, optional: true
  belongs_to :user, optional: true

  validates :event_type, :resource_type, :resource_public_id, :subject_type, :subject_id, presence: true

  scope :expired, -> { where(created_at: ..RETENTION.ago) }

  # Rows whose writer finished and has no older transaction still running. A
  # row outside this could show up behind a cursor that already passed it.
  scope :settled, -> { where("api_events.xact_id < ?", horizon) }

  # The oldest transaction still running
  def self.horizon
    connection.select_value("SELECT txid_snapshot_xmin(txid_current_snapshot())").to_i
  end

  # Writes the event of a change that no callback sees (`update_all`,
  # `update_column`), or one for a type that isn't the record's own. Call it
  # inside the transaction that makes the change.
  def self.record!(record, verb, as: nil, id: nil, **)
    options = record.class.try(:api_event_options) || {}

    write(record, verb, { as:, id: id && -> { id }, ** }.compact.reverse_merge(options))
  end

  def self.write(record, verb, options)
    type = options.fetch(:as).to_s
    raise ArgumentError, "#{type}.#{verb} isn't in openapi/v5/registry.yml" unless Api::V5::Openapi::Loader.registry["event_types"].include?("#{type}.#{verb}")

    organizations = Array.wrap(resolve(record, options[:organization])).compact.uniq
    user = resolve(record, options[:user])
    audience = Array(options[:audience].respond_to?(:call) ? record.instance_exec(&options[:audience]) : options[:audience] || :readers).join(",")
    public_id = options[:id] ? record.instance_exec(&options[:id]) : record.public_id

    (organizations.presence || [nil]).map do |organization|
      next if organization.nil? && user.nil?

      create!(
        event_type: "#{type}.#{verb}", resource_type: type, resource_public_id: public_id,
        subject_type: record.class.polymorphic_name, subject_id: record.id,
        event_id: organization&.id, user_id: user&.id, audience:, rule: options[:rule]&.to_s
      )
    end.compact
  end

  def self.resolve(record, source)
    case source
    when nil then nil
    when Symbol then record.public_send(source)
    else source.arity.zero? ? record.instance_exec(&source) : source.call(record)
    end
  end
  private_class_method :resolve

  def audiences = audience.split(",")

end
