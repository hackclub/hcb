# frozen_string_literal: true

FactoryBot.define do
  factory :tag do
    transient do
      event { association :event }
    end
    tag_list { event.tag_list }
    sequence(:label) { |n| "Tag #{n}" }
    emoji { "🏷️" }
    color { "muted" }
  end
end
