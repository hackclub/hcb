# frozen_string_literal: true

require_relative "../../app/models/concerns/public_identifiable"

class PublicActivity::Activity
  # The organization in `event_id`. Unlike `#event`, it can be preloaded, and for
  # a transfer it's the sending organization rather than the receiving one.
  belongs_to :api_organization, class_name: "Event", foreign_key: :event_id, optional: true

  scope :for_user, ->(user) {
    event_ids = user.events.ids

    where(recipient_type: "User", recipient_id: user.id)
      .or(where(event_id: event_ids))
      .or(where(recipient_type: "Event", recipient_id: event_ids))
  }

  # What the `public_activity/*` partials read off each activity, so rendering
  # a feed doesn't query per row. Nested trackable associations are only
  # preloaded for trackable types that define them; others are skipped.
  scope :preloaded_for_feed, -> {
    preload(
      :recipient,
      owner: { profile_picture_attachment: :blob },
      trackable: [
        :event, :ledger_item, :user, :report, :source_event, :destination_event, :recurring_donation,
        { commentable: :ledger_item },
        { card_grant: :user },
        { canonical_pending_transaction: { ledger_item: [{ linked_object: [:raw_stripe_transactions, :raw_pending_stripe_transaction, { stripe_card: :event }] }, { primary_ledger: :event }] } }
      ]
    )
  }

  scope :for_event, ->(event) {
    where(event_id: event.id)
      .or(where(recipient_type: "Event", recipient_id: event.id))
  }

  # Drops every activity about a rejected transfer or card grant, including the
  # one from when it was created. The public ledger doesn't show them either.
  scope :without_rejected_disbursements, -> {
    where.not(trackable_type: "Disbursement", trackable_id: Disbursement.rejected.select(:id))
  }

  scope :before, ->(time) {
    where(created_at: ..time)
  }

  include Turbo::Broadcastable

  include Hashid::Rails
  hashid_config salt: ""

  include PublicIdentifiable
  set_public_id_prefix :act

  has_one :discord_message, class_name: "Discord::Message", inverse_of: :activity

  # So that every activity with an organization can be found by `event_id`.
  before_create -> { self.event_id ||= recipient_id if recipient_type == "Event" }

  after_create_commit -> {
    # this code has been tested
    # but because this will run so often
    # i don't want it to break other features
    # as it's non-critical, hence this.
    # - @sampoder
    Rails.error.handle do
      streams = []

      if event_id
        event = Event.find(event_id)

        event.users.each do |user|
          streams << [user, "activities"]
          streams << [user, Event.find(event_id), "activities"]
        end

        ::Discord::ProcessNotificationJob.perform_later(self.id) if event.has_discord_guild?
      end

      if recipient.is_a?(User)
        streams << [recipient, "activities"]
      end

      if recipient.is_a?(Event)
        recipient.users.each do |user|
          streams << [user, "activities"]
          streams << [user, recipient, "activities"]
        end
      end

      # Every auditor-role user can switch the feed to "everyone", so each of
      # them needs the firehose stream, not only admins.
      User.auditor.each do |user|
        streams << [user, "admin_activities"]
      end

      streams.uniq.each do |stream|
        broadcast_action_later_to(
          stream,
          action: :prepend,
          target: "activities-1",
          partial: "public_activity/activity",
          locals: { activity: self, current_user: stream.first }
        )
      end
    end

  }

  validate do
    owner.nil? || owner_type == User.name
  end

  def trackable_is_deletable?
    trackable_type.constantize.in?([Reimbursement::Report, WebauthnCredential, Comment, Announcement])
  end

  # An activity can be associated with an event through two columns.
  # `event_id` is typically the org where the action occurred; when the
  # recipient is itself an Event, that's the event the action targeted
  # (for disbursements, `event_id` is the source and `recipient` is the
  # destination — the two differ).
  #
  # `#event` returns the latter when present. Callers that need to know
  # *which id* will be used (e.g. Api::V3::ActivityPolicy, which must
  # authorize against the same event the entity serializes) should use
  # `#serialized_event_id` rather than re-deriving the precedence.
  def serialized_event_id
    recipient_type == "Event" ? recipient_id : event_id
  end

  def event
    id = serialized_event_id
    Event.find(id) if id
  end

  def user
    if recipient_type == "User"
      return User.find(recipient_id)
    end
  end

end
