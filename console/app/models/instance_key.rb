# An instance's own deploy key (DEPLOY-KEY-INSTANCE; docs/backlog/specs/deploy-key-instance.md): what GitHub deploys to it with. Its pair is made
# in the browser, or its public half is pasted, and only that half is here. While the instance is being requested it is in the draft,
# then in the change ({ "deploy_key" => { "tenant", "name", "public_key", "by", "at", "pasted" } }), and once that is applied on the instance's
# record (Instance#deploy_key), which a rename or a move takes along:
#
#   public_key, fingerprint. by, at: who made it and when; none for one that nobody made in this console. pasted: true for one that was.
#   main_at: since when main has its file; none for one that was the tenant's before, until the instance's next rebuild writes it.
#   stranger: true for one that main has and nobody made here, until it is kept with a code. It goes on no instance.
#   instead_of: the fingerprints of those that had its place on main before such a one took it: the instance still has them, so they come
#     off with it.
#
# Replacing it (replaces: the old one's fingerprint, in the change) is one change: the new key's file, and the old one's fingerprint with
# those that were taken off (Generated::OldKeysFile, Instance#old_deploy_keys). One run then takes the old one's place with the new one.
#
# No instance's key is compared with another's (owner, 2026-12-28): the same one may be pasted on two.
module InstanceKey
  MADE = %w[public_key by at pasted].freeze
  NOBODYS = "Nobody made %s's deploy key in this console: look at it in its Settings first".freeze

  class << self
    # What a change or a draft keeps of a key that was made (fingerprint: what the browser worked out from its pair) or pasted, or
    # SshKey::Refused.
    def made(typed, actor:, fingerprint: nil)
      key = SshKey.read(typed)
      found = Integrations::InstanceAccess.fingerprint(key)
      raise SshKey::Refused, "The key didn't arrive as it was made. Try again" unless fingerprint.nil? || fingerprint == found
      raise SshKey::Refused, "That is the console's own key" if found == Integrations::InstanceAccess.current
      own = SshKey.personal.find_by(fingerprint: found) and raise SshKey::Refused, "That key is #{own.name}, which is on every instance already"

      { "public_key" => key, "by" => actor.email, "at" => Time.current.utc.iso8601, "pasted" => (true if fingerprint.nil?) }.compact
    end

    # The change's file for it.
    def file(tenant:, name:, key:, replaces: nil) = { "deploy_key" => { "tenant" => tenant, "name" => name, **key.slice(*MADE), "replaces" => replaces }.compact }

    # What a rebuild writes: its key's file, while main hasn't got it.
    def files_for(instance)
      key = instance.deploy_key
      key && key["main_at"].nil? ? [ file(tenant: instance.tenant, name: instance.name, key:) ] : []
    end

    # The key an applied change put on main is its instance's from now on. One the change only carries under another name, or into
    # another tenant, is on the record already.
    def saved!(change)
      values = change.instance_key or return
      old = change.old_keys
      Instance.current.where(tenant: change.root, name: values["name"]).find_each { _1.update!(deploy_key: record(values), old_deploy_keys: old || _1.old_deploy_keys) }
    end

    def record(values) = { **values.slice(*MADE), "fingerprint" => Integrations::InstanceAccess.fingerprint(values["public_key"]), "main_at" => Time.current.utc.iso8601(6) }

    # Whether main's key for an instance is one that was approved: what this change gives it, what the instance's record has, or what a
    # change gave it that is merged and whose apply hasn't got to the record yet.
    def approved?(public_key, tenant:, name:, change: nil)
      given = change.instance_key if change && change.root == tenant && change.instance_name == name
      names = [ name, (change.renamed_from if change&.kind == "rename" && change.instance_name == name) ].compact
      kept = Instance.current.where(tenant:, name: names).filter_map(&:deploy_key).reject { _1["stranger"] }
      [ given, *kept, merged(tenant, name) ].compact.any? { _1["public_key"] == public_key }
    end

    # The key the last merged change gave the instance, or nil: none did, or the instance or its key left that name since.
    def merged(tenant, name)
      gone = [ Generated::Writer.path_for(tenant, name), Generated::InstanceKeyFile.path_for(tenant, name) ].map { [ { delete: _1 } ].to_json }
      ChangeRequest.where.not(merge_sha: nil).where("files @> ? OR files @> ? OR files @> ?", [ { deploy_key: { tenant:, name: } } ].to_json, *gone).order(:merged_at, :id).last&.instance_key
    end

    # A key made for a tenant before a key was one instance's: each instance that has one keeps it as its own, its own tenant's first.
    # Another's is one that it kept when it moved. None that was taken off it.
    def carry_over!(tenant)
      SshKey.where(kind: "deploy").sort_by { [ _1.tenant == tenant ? 0 : 1, _1.id ] }.each do |key|
        Instance.current.where(tenant:, deploy_key: nil).where("ssh_keys @> ?", [ { fingerprint: key.fingerprint } ].to_json).where.not("old_deploy_keys @> ?", [ key.fingerprint ].to_json).find_each { keep_tenants!(_1, key) }
      end
    end

    # That key as the instance's own.
    def keep_tenants!(instance, key)
      instance.update!(deploy_key: { "public_key" => key.public_key, "fingerprint" => key.fingerprint, "by" => key.made_by_label, "at" => key.made_at&.utc&.iso8601 }.compact)
    end

    # Whether an instance with these services gets one: nothing is deployed to one that is only a runner or a tunnel. Docker comes with them.
    def for_services?(names)
      names -= %w[docker]
      names.empty? || (names - [ ServiceCatalog::TUNNEL, ServiceCatalog::RUNNER ]).any?
    end

    # Those of a tenant whose key was approved and that aren't known to have it.
    def owed(tenant) = Instance.current.where(tenant:, in_git: true, in_state: true).where.not(deploy_key: nil).order(:name).select(&:deploy_key_owed?)

    # Asks to give an instance that is there its deploy key: a change to approve, or SshKey::Refused. replaces: the fingerprint of the
    # one it has, as the page showed it, whose place the new one takes.
    def propose!(instance:, key:, actor:, replaces: nil)
      ChangeRequest.transaction do
        RequestLock.take
        instance.reload
        raise SshKey::Refused, "#{instance.name}'s deploy key is another by now. Reload the page" unless instance.deploy_key&.fetch("fingerprint") == replaces.presence
        raise SshKey::Refused, "That is #{instance.name}'s deploy key already" if replaces.present? && replaces == Integrations::InstanceAccess.fingerprint(key["public_key"])
        raise SshKey::Refused, "#{instance.name} isn't in git and in Terraform's state yet" unless instance.instance_file && instance.in_state?
        open = ChangeRequest.pending_for(instance) and raise SshKey::Refused, "Change ##{open.id} is open: finish it first"
        raise SshKey::Refused, "#{instance.name}'s new key goes on first" if goes_on?(instance)

        ChangeRequest.propose!(root: instance.tenant, kind: "deploy_key", title: "#{replaces.present? ? 'Replace' : 'Add'} #{instance.name}'s deploy key", files: [ file(tenant: instance.tenant, name: instance.name, key:, replaces: replaces.presence) ], actor:)
      end
    rescue ChangeRequest::Held => e
      raise SshKey::Refused, e.message
    end

    # The fingerprints of the keys that go when the one an instance has is replaced or removed: those a stranger's took the place of, then it.
    def going(instance) = [ *instance.deploy_key["instead_of"], instance.deploy_key["fingerprint"] ]

    # Whether its key waits for it to be back, or is being put on it now: no other takes its place until then.
    def goes_on?(instance) = instance.deploy_key_owed? && (instance.power_state == "off" || running(instance).present?)

    def running(instance) = Run.where(job_type: "ssh_keys", root: instance.tenant, state: %w[queued running]).last

    # One that main has and nobody made here is the owner's after all: he gave a code for it.
    def keep!(instance, actor:)
      instance.with_lock do
        next unless instance.deploy_key&.fetch("stranger", nil)

        instance.update!(deploy_key: instance.deploy_key.except("stranger").merge("by" => actor.email, "at" => Time.current.utc.iso8601, "pasted" => true))
        Audit.record(actor:, action: Audit::Actions::INSTANCE_KEY_KEPT, target: instance, changes: { "fingerprint" => instance.deploy_key["fingerprint"] })
      end
    end
  end
end
