module InstancesHelper
  def instance_state(instance)
    return status(:warn, "Not created yet") unless instance.in_state
    return status(:warn, "Not in git") unless instance.in_git

    case instance.power_state
    when "on" then status(:ok, "Running")
    when "off" then status(:fail, "Stopped")
    when "suspended" then status(:warn, "Suspended")
    else status(:warn, "Unknown")
    end
  end
end
