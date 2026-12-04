namespace :credentials do
  desc "Print a new key pair for sealed provider credentials (CREDENTIALS_PUBLIC_KEY for both roles, CREDENTIALS_PRIVATE_KEY for the worker only)"
  task keypair: :environment do
    public_key, private_key = CredentialBox.generate_keypair
    puts "CREDENTIALS_PUBLIC_KEY=#{public_key}"
    puts "CREDENTIALS_PRIVATE_KEY=#{private_key}"
    warn "Store the private key as a worker secret only. Changing the pair makes every saved credential unreadable: " \
         "each integration's credential must then be saved again."
  end
end
