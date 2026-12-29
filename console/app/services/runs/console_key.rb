module Runs
  # The console's own public key on every instance it makes or rebuilds (CONSOLE-SSH-KEY): derived by the worker from the
  # Instance access key and given to Terraform in admin_ssh_public_keys, beside the keys git lists, so cloud-init lets the
  # console in at first boot. Every plan of a tenant's root gets it, so they agree on an instance that isn't made yet; one
  # that exists ignores the list (modules/vm). Nothing of it is written to git.
  #
  # It is in the user data, so the plan's fingerprint covers it: a key replaced between the approval and the apply gives
  # another plan, which waits for a new approval.
  class ConsoleKey
    VARIABLE = "admin_ssh_public_keys".freeze
    COMMENT = "homelab-console-worker".freeze
    # The list as a tfvars file has it: quoted keys, commas and comments, nothing else.
    LIST = /^[ \t]*#{VARIABLE}[ \t]*=[ \t]*\[(?<items>(?:[\s,]|#[^\n]*|\/\/[^\n]*|"[^"\\$%\n]*")*)\]/
    ITEM = /#[^\n]*|\/\/[^\n]*|"([^"]*)"/

    attr_reader :fingerprint

    # private_key: as the worker opened it. It goes to ssh-keygen in a folder of its own (VmAccess.public_key), never to
    # Terraform.
    def initialize(private_key)
      public_key = Integrations::Checks::VmAccess.public_key(private_key)
      raise Failure.new("refused", "the Instance access key can't be read: test it in Settings, Integrations. Nothing was planned") unless public_key

      refusal = Integrations::Checks::VmAccess.refusal(public_key)
      raise Failure.new("refused", "the Instance access key can't be used: #{refusal}. Nothing was planned") if refusal

      @key = public_key.split(" ").first(2).join(" ")
      @fingerprint = Integrations::InstanceAccess.fingerprint(@key)
    end

    # Whether a plan's instance gets the key, from the first boot's data it would be made with (cloud-init's user data, in
    # base64); true when the plan doesn't say. Only looked in, never shown.
    def given?(instance)
      data = instance.dig("change", "after").to_h["extra_config"].to_h["guestinfo.userdata"]
      data.nil? || data.unpack1("m").include?(@key)
    end

    # Terraform's argument for var_files (paths, in the order Terraform reads them), or none when git lists every key
    # already, whatever its comment: none is on an instance twice. One the console had before isn't given. deploy: a tenant's deploy key with its comment, for a
    # change from before a key was one instance's (TerraformWork#tenant_key).
    def arguments(var_files, deploy: nil)
      main = self.class.listed(var_files)
      listed = SshKey.without_earlier(main, own: @fingerprint)
      missing = [ "#{@key} #{COMMENT}", deploy ].compact.reject { |key| listed.any? { _1.split(" ").first(2) == key.split(" ").first(2) } }
      return [] if missing.empty? && listed == main

      [ "-var=#{VARIABLE}=#{JSON.generate([ *listed, *missing ])}" ]
    end

    # Whether a tfvars file sets the list.
    def self.sets?(path) = File.read(path).match?(/^\s*"?#{VARIABLE}"?\s*=/)

    # The keys git lists: the last file that sets them wins, as in Terraform. A list the console can't read is refused,
    # never replaced: the owner's own key would be left off.
    def self.listed(var_files)
      text = var_files.reverse.find { sets?(_1) }&.then { File.read(_1) } or return []
      found = LIST.match(text) or raise Failure.new("refused", "#{VARIABLE} isn't a plain list of keys in git, so the console can't add its own: nothing was planned")

      found[:items].scan(ITEM).flatten.compact
    end
  end
end
