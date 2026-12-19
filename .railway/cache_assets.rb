# frozen_string_literal: true

# Use the development asset settings and the bundles already built by Yarn.
# Without a manifest, the first asset helper walks the whole Sprockets tree.
require_relative "../config/environment"

app = Rails.application
app.assets_manifest.compile(app.config.assets.precompile)
%w[dark.js application.js bundle.js application.css].each do |path|
  filename = app.assets_manifest.assets.fetch(path)
  raise "Missing compiled asset: #{path}" unless Rails.public_path.join("assets", filename).file?
end
