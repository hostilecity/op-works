# The console's areas (FR-S.6). Until later phases give them data, each shows an empty state
# that says what will appear and which phase brings it.
class PagesController < ApplicationController
  AREAS = {
    overview: [ "Overview", "Instances by state, the newest image, last night's backups and what is waiting for your approval.", "Phase 1 (P1-OVERVIEW)" ],
    instances: [ "Instances", "Every VM in each project's Terraform root, with its state, size, image, services, backup and agent.", "Phase 1 (P1-IMPORT)" ],
    images: [ "Images", "The weekly hardened image builds, their gates and which one new VMs use.", "Phase 3" ],
    services: [ "Services", "The Ansible role catalog, what is installed where, and drift.", "Phase 4" ],
    backups: [ "Backups", "Backup policies, runs, restore tests and offsite targets.", "Phase 5" ],
    activity: [ "Activity", "Every plan, apply, build and approval, with its log.", "Phase 1 (P1-RUNS)" ]
  }.freeze

  AREAS.each_key do |area|
    define_method(area) do
      @title, @what, @phase = AREAS.fetch(area)
      render :area
    end
  end
end
