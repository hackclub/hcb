# frozen_string_literal: true

require "rails_helper"

RSpec.describe SensitiveFields, type: :controller do
  include SessionSupport
  render_views

  # spec/support/sensitive_fields.rb declares AchTransfer#routing_number,
  # visible if Authz::AchTransferPolicy#view_account_routing_numbers? (admins
  # and managers).
  controller(ApplicationController) do
    skip_after_action :verify_authorized

    def index
      @transfer = AchTransfer.find(params[:transfer_id])

      case params[:view]
      when "unchecked"
        render inline: "<%= @transfer.routing_number %>"
      when "checked"
        render inline: "<% if allowed_to?(:view_account_routing_numbers?, @transfer) %><%= @transfer.routing_number %><% end %>"
      when "checked_through_pundit"
        render inline: "<% if policy(@transfer).view_account_routing_numbers? %><%= @transfer.routing_number %><% end %>"
      when "ignores_answer"
        render inline: "<% allowed_to?(:view_account_routing_numbers?, @transfer) %><%= @transfer.routing_number %>"
      when "checked_in_controller"
        @show_numbers = allowed_to?(:view_account_routing_numbers?, @transfer)
        render inline: "<%= @transfer.routing_number if @show_numbers %>"
      when "none"
        render plain: @transfer.routing_number
      when "unsaved"
        @typed = @transfer.routing_number
        render inline: "<%= AchTransfer.new(routing_number: @typed).routing_number %>"
      end
    end
  end

  let(:event) { create(:event, :with_positive_balance) }
  let(:transfer) { create(:ach_transfer, event:) }
  let(:member) { create(:organizer_position, event:, role: :member).user }
  let(:manager) { create(:organizer_position, event:, role: :manager).user }

  it "raises when a view shows the field without asking its rule, even to someone the rule allows" do
    create_session(manager, verified: true)

    expect { get :index, params: { transfer_id: transfer.id, view: "unchecked" } }
      .to raise_error(ActionView::Template::Error, /shows AchTransfer#routing_number without asking Authz::AchTransferPolicy#view_account_routing_numbers\? first/)
  end

  it "raises when a view shows the field after its rule said no" do
    create_session(member, verified: true)

    expect { get :index, params: { transfer_id: transfer.id, view: "ignores_answer" } }
      .to raise_error(ActionView::Template::Error, /shows AchTransfer#routing_number but Authz::AchTransferPolicy#view_account_routing_numbers\? denies this viewer/)
  end

  it "shows the field after its rule said yes" do
    create_session(manager, verified: true)

    get :index, params: { transfer_id: transfer.id, view: "checked" }

    expect(response.body).to eq(transfer.routing_number)
  end

  # Remove with Pundit.
  it "counts the rule asked through a Pundit facade" do
    create_session(manager, verified: true)

    get :index, params: { transfer_id: transfer.id, view: "checked_through_pundit" }

    expect(response.body).to eq(transfer.routing_number)
  end

  it "hides the field after its rule said no" do
    create_session(member, verified: true)

    get :index, params: { transfer_id: transfer.id, view: "checked" }

    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include(transfer.routing_number)
  end

  it "counts the rule asked in the controller" do
    create_session(manager, verified: true)

    get :index, params: { transfer_id: transfer.id, view: "checked_in_controller" }

    expect(response.body).to eq(transfer.routing_number)
  end

  it "doesn't check reads outside views" do
    create_session(member, verified: true)

    get :index, params: { transfer_id: transfer.id, view: "none" }

    expect(response.body).to eq(transfer.routing_number)
  end

  it "doesn't check records that aren't saved yet" do
    create_session(member, verified: true)

    get :index, params: { transfer_id: transfer.id, view: "unsaved" }

    expect(response.body).to eq(transfer.routing_number)
  end
end
