# The time zones a person or a schedule can have (LOCAL-TIME, FR-S.6), by their IANA names, as the system's time zone data
# lists them: what the browser gives, what systemd on an instance reads, and what the services file holds.
module TimeZones
  UTC = "UTC".freeze
  # What browsers still call some of them (Unicode CLDR keeps a zone's first name), which Debian and Ubuntu ship apart.
  RENAMED = {
    "Etc/UTC" => UTC, "Etc/GMT" => UTC, "GMT" => UTC, "Africa/Asmera" => "Africa/Asmara", "America/Buenos_Aires" => "America/Argentina/Buenos_Aires",
    "America/Catamarca" => "America/Argentina/Catamarca", "America/Coral_Harbour" => "America/Atikokan", "America/Cordoba" => "America/Argentina/Cordoba",
    "America/Godthab" => "America/Nuuk", "America/Indianapolis" => "America/Indiana/Indianapolis", "America/Jujuy" => "America/Argentina/Jujuy",
    "America/Louisville" => "America/Kentucky/Louisville", "America/Mendoza" => "America/Argentina/Mendoza", "Asia/Calcutta" => "Asia/Kolkata",
    "Asia/Katmandu" => "Asia/Kathmandu", "Asia/Rangoon" => "Asia/Yangon", "Asia/Saigon" => "Asia/Ho_Chi_Minh", "Atlantic/Faeroe" => "Atlantic/Faroe",
    "Europe/Kiev" => "Europe/Kyiv", "Pacific/Enderbury" => "Pacific/Kanton", "Pacific/Ponape" => "Pacific/Pohnpei", "Pacific/Truk" => "Pacific/Chuuk"
  }.freeze

  module_function

  # UTC, then every zone by its city.
  def names = (@names ||= [ UTC, *listed.sort_by { [ city(_1), _1 ] } ].freeze)

  # The name of the list for what a browser calls it, or nil.
  def known(name)
    name = RENAMED.fetch(name.to_s, name.to_s)
    name if names.include?(name)
  end

  def [](name) = (ActiveSupport::TimeZone[name] if names.include?(name))

  # "New York" for America/New_York; a name that isn't of the list, which a form refuses, as it was given.
  def label(name) = names.include?(name) ? city(name) : name.to_s

  def city(name) = name.split("/").last.tr("_", " ")

  # The names in zone.tab, which has each zone by the name in use now.
  def listed
    File.readlines(File.join(TZInfo::DataSource.get.zoneinfo_dir, "zone.tab"), chomp: true).reject { _1.start_with?("#") }.map { _1.split("\t")[2] }
  end
end
