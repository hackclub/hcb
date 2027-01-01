# frozen_string_literal: true

json.partial! "api/v5/users/user", user: @user
v5_permissions json, @user
