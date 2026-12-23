# frozen_string_literal: true

# == Schema Information
#
# Table name: ahoy_messages
#
#  id        :bigint           not null, primary key
#  content   :text
#  mailer    :string
#  sent_at   :datetime
#  subject   :text
#  to        :string
#  user_id   :bigint
#  user_type :string
#
# Indexes
#
#  index_ahoy_messages_on_to    (to)
#  index_ahoy_messages_on_user  (user_type,user_id)
#
module Ahoy
  class Message < ApplicationRecord
    self.table_name = "ahoy_messages"

    belongs_to :user, polymorphic: true, optional: true

    include PgSearch::Model
    pg_search_scope :search_subject, against: :subject

    encrypts :content

    def as_mail
      @as_mail ||= Mail.new(content)
    end

    # Nil when the email has no HTML body
    def html_content
      body_part("text/html")&.decoded
    end

    def text_content
      body_part("text/plain")&.decoded
    end

    private

    # An email with a single body has no parts, so the mail itself is a candidate
    def body_part(mime_type)
      [as_mail, *as_mail.all_parts].find { |part| part.mime_type == mime_type && !part.attachment? }
    end

  end
end
