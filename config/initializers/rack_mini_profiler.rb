# frozen_string_literal: true

# https://github.com/MiniProfiler/rack-mini-profiler?tab=readme-ov-file#configuration-options
Rack::MiniProfiler.config.position = "bottom-left"
Rack::MiniProfiler.config.skip_paths = Array(Rack::MiniProfiler.config.skip_paths) + %w[/api /up /storage]
