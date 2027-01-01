# frozen_string_literal: true

FactoryBot.define do
  factory :event_scoped_tag, class: "Event::ScopedTag" do
    association :parent_event, factory: :event
    sequence(:name) { |n| "Region #{n}" }
  end
end
