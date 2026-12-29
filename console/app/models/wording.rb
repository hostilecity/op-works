# A plain instruction ("Grow volume data") as what is happening and what happened, by its first word: a change's title
# (ChangeTitle), its step's (ChangeSteps) and a run's (RunTitle) all read so. Another word stays as it is.
module Wording
  FORMS = {
    "Abandon" => %w[Abandoning Abandoned], "Add" => %w[Adding Added], "Allow" => %w[Allowing Allowed], "Assign" => %w[Assigning Assigned], "Attach" => %w[Attaching Attached], "Back" => %w[Backing Backed],
    "Bring" => %w[Bringing Brought], "Build" => %w[Building Built], "Bypass" => %w[Bypassing Bypassed], "Cancel" => %w[Cancelling Cancelled], "Carry" => %w[Carrying Carried], "Change" => %w[Changing Changed], "Check" => %w[Checking Checked],
    "Clean" => %w[Cleaning Cleaned], "Close" => %w[Closing Closed], "Connect" => %w[Connecting Connected], "Create" => %w[Creating Created], "Delete" => %w[Deleting Deleted], "Detach" => %w[Detaching Detached], "Edit" => %w[Editing Edited],
    "Finish" => %w[Finishing Finished], "Get" => %w[Getting Got], "Grow" => %w[Growing Grew], "Install" => %w[Installing Installed], "Let" => %w[Letting Let], "Maintain" => %w[Maintaining Maintained], "Measure" => %w[Measuring Measured],
    "Move" => %w[Moving Moved], "Open" => %w[Opening Opened], "Point" => %w[Pointing Pointed], "Prepare" => %w[Preparing Prepared], "Protect" => %w[Protecting Protected], "Put" => %w[Putting Put], "Read" => %w[Reading Read], "Reboot" => %w[Rebooting Rebooted],
    "Rebuild" => %w[Rebuilding Rebuilt], "Release" => %w[Releasing Released], "Remove" => %w[Removing Removed], "Rename" => %w[Renaming Renamed], "Replace" => %w[Replacing Replaced], "Resize" => %w[Resizing Resized], "Restart" => %w[Restarting Restarted],
    "Restore" => %w[Restoring Restored], "Retire" => %w[Retiring Retired], "Route" => %w[Routing Routed], "Save" => %w[Saving Saved], "Set" => %w[Setting Set], "Shut" => [ "Shutting", "Shut" ],
    "Start" => %w[Starting Started], "Stop" => %w[Stopping Stopped], "Test" => %w[Testing Tested], "Tidy" => %w[Tidying Tidied], "Turn" => %w[Turning Turned], "Unassign" => %w[Unassigning Unassigned], "Undo" => %w[Undoing Undid],
    "Uninstall" => %w[Uninstalling Uninstalled], "Unmount" => %w[Unmounting Unmounted], "Update" => %w[Updating Updated]
  }.freeze

  module_function

  def doing(text) = formed(text, 0)

  def done(text) = formed(text, 1)

  def formed(text, index)
    word, rest = text.split(" ", 2)
    [ FORMS[word.upcase_first]&.at(index) || word, rest ].compact.join(" ")
  end
end
