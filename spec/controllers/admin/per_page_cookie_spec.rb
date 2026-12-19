# frozen_string_literal: true

require "rails_helper"

RSpec.describe AdminController, type: :controller do
  include SessionSupport

  before do
    create_session(create(:user, :make_admin), verified: true)
  end

  it "remembers the chosen page size for the list" do
    get :disbursements, params: { per: 50 }
    expect(controller.instance_variable_get(:@per)).to eq(50)

    get :disbursements
    expect(controller.instance_variable_get(:@per)).to eq(50)
  end

  it "lets a later per param override the remembered one" do
    get :disbursements, params: { per: 50 }
    get :disbursements, params: { per: 100 }
    get :disbursements

    expect(controller.instance_variable_get(:@per)).to eq(100)
  end

  it "forgets the page size once the default is picked again" do
    get :disbursements, params: { per: 50 }
    get :disbursements, params: { per: 20 }

    expect(cookies[:per_page_admin_disbursements]).to be_nil
  end

  it "keeps each list's page size separate" do
    get :disbursements, params: { per: 50 }
    get :donations

    expect(controller.instance_variable_get(:@per)).to eq(20)
  end

  it "clamps a tampered cookie" do
    cookies[:per_page_admin_disbursements] = "100000"
    get :disbursements

    expect(controller.instance_variable_get(:@per)).to eq(200)
  end

  it "falls back to the default for a non-numeric or non-positive cookie" do
    ["abc", "0", "-5"].each do |value|
      cookies[:per_page_admin_disbursements] = value
      get :disbursements

      expect(controller.instance_variable_get(:@per)).to eq(20)
    end
  end
end
