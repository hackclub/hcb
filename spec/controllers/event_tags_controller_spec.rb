# frozen_string_literal: true

require "rails_helper"

RSpec.describe EventTagsController do
  include SessionSupport

  describe "#create" do
    let(:event) { create(:event) }

    context "as a manager who isn't an admin" do
      before do
        user = create(:user)
        create(:organizer_position, user:, event:, role: :manager)
        create_session(user, verified: true)
      end

      it "refuses without creating the tag" do
        expect { post(:create, params: { event_id: event.slug, name: "Climate" }) }.not_to change(EventTag, :count)

        expect(flash[:error]).to eq("You are not authorized to perform this action.")
      end
    end

    context "as an admin" do
      before { create_session(create(:user, :make_admin), verified: true) }

      it "creates the tag and adds it to the organization" do
        post(:create, params: { event_id: event.slug, name: " Climate " })

        expect(event.event_tags.sole.name).to eq("Climate")
      end

      it "reuses a tag that already exists" do
        tag = EventTag.create!(name: "Climate")

        expect { post(:create, params: { event_id: event.slug, name: "Climate" }) }.not_to change(EventTag, :count)

        expect(event.event_tags).to contain_exactly(tag)
      end

      it "doesn't create a tag with a blank name" do
        expect { post(:create, params: { event_id: event.slug, name: " " }) }.to raise_error(ActiveRecord::RecordInvalid)
        expect(EventTag.count).to eq(0)
      end
    end
  end
end
