# frozen_string_literal: true

# The signed-in home page finds payments waiting on the current user by
# `payees.email` (User#unassociated_payments_received). Nothing indexes that
# column, so every home page load needs a sequential scan.
class AddEmailIndexToPayees < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    # A concurrent build waits for older transactions to finish. The build's
    # lock doesn't block reads or writes, so it can wait longer than the
    # default lock timeout instead of failing the deploy.
    safety_assured { execute "SET lock_timeout = '2min'" }

    # A failed concurrent build leaves an invalid index behind, which
    # `if_not_exists` would otherwise skip. Drop it so it's rebuilt.
    if index_exists?(:payees, :email, valid: false)
      remove_index :payees, :email, algorithm: :concurrently
    end

    # User#unassociated_payments_received (the signed-in home page) and PayeesController#check_email
    add_index :payees, :email, algorithm: :concurrently, if_not_exists: true
  end

  def down
    remove_index :payees, :email, algorithm: :concurrently, if_exists: true
  end

end
