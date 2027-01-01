# frozen_string_literal: true

require "rails_helper"

# The spending control pages, end to end: the policies are reached through
# `authorize!` in the controllers and `allowed_to?` in the view.
RSpec.describe "Authorization matrix: spending controls", type: :request do
  managers = %i[manager parent_manager]
  controls_page = /\/spending\/controls\z/
  # Whether the example is one of the matrix's "allows <persona>" rows.
  allowed_row = -> { RSpec.current_example.description.start_with?("allows") }

  describe "GET /:event/team/:position/spending/controls" do
    role_matrix(interface: :web, allowed: managers + %i[auditor admin],
                authorizes: ->(_event) { [:index?, OrganizerPosition::Spending::Control] }) do |_user, event|
      position = create(:organizer_position, event:, role: :member)
      OrganizerPosition::Spending::Control.create!(organizer_position: position)

      get event_organizer_position_spending_controls_path(event, position)
    end
  end

  describe "GET the viewer's own controls" do
    role_matrix(interface: :web, personas: %i[reader member manager], allowed: %i[reader member manager]) do |user, event|
      get event_organizer_position_spending_controls_path(event, OrganizerPosition.find_by!(event:, user:))
    end
  end

  describe "POST /:event/team/:position/spending/controls" do
    role_matrix(interface: :web, allowed: managers + %i[admin], allowed_redirect: controls_page,
                authorizes: ->(_event) { [:create?, OrganizerPosition::Spending::Control] }) do |_user, event|
      @position = create(:organizer_position, event:, role: :member)

      post event_organizer_position_spending_controls_path(event, @position)
    end

    after { expect(@position.spending_controls.count).to eq(instance_exec(&allowed_row) ? 1 : 0) }
  end

  describe "POST controls on a manager" do
    role_matrix(interface: :web, allowed: %i[admin], allowed_redirect: controls_page) do |_user, event|
      post event_organizer_position_spending_controls_path(event, create(:organizer_position, event:, role: :manager))
    end
  end

  describe "DELETE /:event/team/:position/spending/controls/:id" do
    role_matrix(interface: :web, allowed: managers + %i[admin], allowed_redirect: controls_page,
                authorizes: ->(_event) { [:destroy?, @control] }) do |_user, event|
      position = create(:organizer_position, event:, role: :member)
      @control = OrganizerPosition::Spending::Control.create!(organizer_position: position)

      delete event_organizer_position_spending_control_path(event, position, @control)
    end

    # The control is kept, as history, even though it has no allowances.
    after { expect(@control.reload.active).to be(!instance_exec(&allowed_row)) }
  end

  it "lists a past control that had no allowances" do
    event = create(:event)
    position = create(:organizer_position, event:, role: :member)
    OrganizerPosition::Spending::Control.create!(organizer_position: position).deactivate
    authz_sign_in(create(:organizer_position, event:, role: :manager).user)

    get event_organizer_position_spending_controls_path(event, position)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include("View <strong>1</strong> previous spending controls")
  end

  describe "a member lifting their own control" do
    role_matrix(interface: :web, personas: %i[reader member], allowed: []) do |user, event|
      position = OrganizerPosition.find_by!(event:, user:)
      control = OrganizerPosition::Spending::Control.create!(organizer_position: position)

      delete event_organizer_position_spending_control_path(event, position, control)
    end
  end

  describe "POST /:event/team/:position/spending/controls/:control_id/allowances" do
    role_matrix(interface: :web, allowed: managers + %i[admin], allowed_redirect: controls_page,
                authorizes: ->(_event) { [:create?, OrganizerPosition::Spending::Control::Allowance] }) do |_user, event|
      position = create(:organizer_position, event:, role: :member)
      @control = OrganizerPosition::Spending::Control.create!(organizer_position: position)

      post event_organizer_position_spending_control_allowances_path(event, position, @control),
           params: { organizer_position_spending_control_allowance: { amount: "25", operation: "add", memo: "Snacks" } }
    end

    after { expect(@control.allowances.count).to eq(instance_exec(&allowed_row) ? 1 : 0) }
  end

  describe "a member raising their own allowance" do
    role_matrix(interface: :web, personas: %i[reader member], allowed: []) do |user, event|
      position = OrganizerPosition.find_by!(event:, user:)
      control = OrganizerPosition::Spending::Control.create!(organizer_position: position)

      post event_organizer_position_spending_control_allowances_path(event, position, control),
           params: { organizer_position_spending_control_allowance: { amount: "25", operation: "add", memo: "For me" } }
      expect(control.allowances.count).to eq(0)
    end
  end
end
