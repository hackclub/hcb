# frozen_string_literal: true

class AddDonationHeaderImageCropToEvents < ActiveRecord::Migration[8.1]
  # rubocop:disable Rails/BulkChangeTable
  def change
    add_column :events, :donation_header_image_focal_x, :float, null: false, default: 50.0
    add_column :events, :donation_header_image_focal_y, :float, null: false, default: 50.0
    add_column :events, :donation_header_image_zoom, :float, null: false, default: 1.0
  end
  # rubocop:enable Rails/BulkChangeTable

end
