# frozen_string_literal: true

require "rails_helper"

RSpec.describe Event::ScopedTagsController do
  include SessionSupport

  let(:user) { create(:user) }
  let(:parent) { create(:event) }
  let(:subevent) { create(:event, parent:) }
  let!(:scoped_tag) { Event::ScopedTag.create!(name: "Chapter", parent_event: parent) }

  before do
    create(:organizer_position, user:, event: parent, role: :manager)
    create_session(user, verified: true)
  end

  describe "#destroy" do
    def destroy(event)
      delete(:destroy, params: { event_id: event.slug, id: scoped_tag.id }, format: :turbo_stream)
    end

    it "deletes the parent organization's tag and drops the divider after the last one", :aggregate_failures do
      destroy(parent)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(ERB::Util.html_escape("[data-scoped-tag='#{scoped_tag.id}']"), ".scoped-tags__divider")
      expect(Event::ScopedTag.exists?(scoped_tag.id)).to be(false)
    end

    it "keeps the divider while the parent organization has other tags" do
      Event::ScopedTag.create!(name: "Region", parent_event: parent)

      destroy(parent)

      expect(response.body).not_to include(".scoped-tags__divider")
    end

    it "does not find the tag through another organization's URL", :aggregate_failures do
      expect { destroy(create(:event)) }.to raise_error(ActiveRecord::RecordNotFound)
      expect(Event::ScopedTag.exists?(scoped_tag.id)).to be(true)
    end
  end

  describe "#toggle_tag" do
    def toggle(event)
      post(:toggle_tag, params: { event_id: event.slug, id: scoped_tag.id })
    end

    it "adds and removes the parent organization's tag on a sub-organization", :aggregate_failures do
      toggle(subevent)
      expect(subevent.scoped_tags.reload).to eq([scoped_tag])

      toggle(subevent)
      expect(subevent.scoped_tags.reload).to be_empty
    end

    it "does not tag another organization's sub-organization", :aggregate_failures do
      other_subevent = create(:event, parent: create(:event))

      toggle(other_subevent)

      expect(flash[:error]).to include("different parent organization")
      expect(other_subevent.scoped_tags.reload).to be_empty
    end
  end
end
