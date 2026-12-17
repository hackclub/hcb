# frozen_string_literal: true

class Ledger
  class Item
    # What a Ledger::Item needs beyond Commentable's defaults to carry a
    # transaction's comments (#14105).
    module Commenting
      extend ActiveSupport::Concern

      included do
        # Comments are polymorphic with no foreign key, so an item can't be
        # destroyed until merge/prune code moves its comments to the surviving item.
        has_many :comments, -> { order(:created_at) }, as: :commentable, inverse_of: :commentable, dependent: :restrict_with_error
      end

      # Either side of a transfer between two organizations
      def is_disbursement?
        linked_object_type.in?(%w[Disbursement::Outgoing Disbursement::Incoming])
      end

      # Comments shared with the other side of a transfer live on the
      # Disbursement itself; ones shared with a payee live on the Payment a
      # payout belongs to (see Commentable#all_comments).
      def shared_commentable
        is_disbursement? ? linked_object.disbursement : linked_object.try(:payment)
      end

      def comment_counterpart
        hcb_code
      end

      def comment_recipients_for(comment)
        event = comment_event

        users = unshared_comments.map(&:user)
        users += unshared_comments.flat_map(&:mentioned_users)
        users += event.users.reject(&:my_threads?) if event
        users << author if author

        if comment.admin_only?
          users << event.point_of_contact if event&.point_of_contact
          return users.uniq.select(&:auditor?).reject(&:no_threads?).excluding(comment.user).collect(&:email_address_with_name)
        end

        users.uniq.excluding(comment.user).reject(&:no_threads?).collect(&:email_address_with_name)
      end

      def comment_mailer_subject
        "New comment on #{memo}."
      end

      def comment_mentionable(current_user: nil)
        event = comment_event

        users = unshared_comments.includes(:user).map(&:user)
        users += unshared_comments.flat_map(&:mentioned_users)
        if event
          users += event.users if !current_user || Authz.for(current_user).allowed_to?(:team?, event)
          users << event.point_of_contact
        end

        users.compact.uniq
      end

      private

      def comment_event
        primary_ledger&.event || primary_ledger&.card_grant&.event
      end

    end

  end

end
