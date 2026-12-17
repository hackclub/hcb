# frozen_string_literal: true

class AddDonationRedirectUrlToEventConfigurations < ActiveRecord::Migration[8.1]
  def change
    add_column :event_configurations, :donation_redirect_url, :string
  end

end
