# frozen_string_literal: true

# `before_all` pins the test connection for a whole group, and each example's
# transaction pins it again. Rails' `pin_connection!` gives the connection a new
# lock every time, so a request the browser sent late in one example can hold
# the old lock while the next example takes the new one, and the two threads
# then wait on each other for good. Keep the lock the connection was pinned with.
module KeepPinnedConnectionLock
  def pin_connection!(lock_thread)
    super(@pinned_connection ? false : lock_thread)
  end
end

ActiveRecord::ConnectionAdapters::ConnectionPool.prepend(KeepPinnedConnectionLock)
