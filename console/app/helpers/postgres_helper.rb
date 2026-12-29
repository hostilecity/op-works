# The PostgreSQL tab (SERVICE-TABS-POSTGRES; mockups services-v3-postgres*.html): its read, backups and sizes in words.
module PostgresHelper
  # The runs the tab lists under Recent runs: its own and its backups'.
  RECENT_JOB_TYPES = %w[backup_now restore_test restore postgres_maintenance postgres_upgrade].freeze
  DIALOGS = %w[restore restore_confirm restore_test backup_settings vacuum reindex terminate upgrade who].freeze

  # Who uses it, or what is on its way: until its change is done, neither is so.
  def postgres_use_state(use)
    words = ->(others) { others ? "Apps on other instances too" : "Apps on #{use.instance.name}" }
    change = use.changing or return words.(use.now?)
    safe_join([ words.(change.use == PostgresUse::OTHERS), ", once ", link_to("change ##{change.id}", change_request_path(change), class: "underline"), " is done" ])
  end

  # "1.24 M", "642 k", "48": a row estimate.
  def pg_rows(count)
    count = count.to_i
    return number_with_delimiter(count) if count < 10_000
    return "#{(count / 1000.0).round} k" if count < 1_000_000

    "#{(count / 1_000_000.0).round(2).to_s.delete_suffix('.0')} M"
  end

  def pg_bytes(bytes) = number_to_human_size(bytes.to_i)

  def pg_pct(value) = "#{value.to_f.round(1).to_s.delete_suffix('.0')}%"

  def pg_dead_pct(live, dead)
    total = live.to_i + dead.to_i
    total.zero? ? 0.0 : 100.0 * dead.to_i / total
  end

  # "Today 11:20", "Yesterday 23:05", "6 days ago", or "Never" for a time the read gave in seconds.
  def pg_when(epoch, capital: true)
    return capital ? "Never" : "never" unless epoch

    time = Time.zone.at(epoch.to_i)
    return local_time(time, :near, capital: capital) if days_ago(time).in?([ 0, 1 ])

    time_ago(time)
  end

  def pg_duration(seconds) = duration_words(seconds)

  # The restore dialog's time: as typed, or the moment that the confirmation carries back, in the zone the field is in.
  def restore_time_field(text)
    moment = RestoreTime.exact(text)
    moment ? RestoreTime.field(moment, Current.zone) : text
  end

  # Where the policy's backups go in the Backup bucket.
  def pg_repository(inputs, instance)
    bucket = Integration.for("backup_bucket").settings.to_h["bucket"].presence || "BUCKET"
    folder = inputs["folder"] || instance.name # its first name, once it was renamed (INSTANCE-RENAME)
    inputs["method"] == "pgbackrest" ? "gs://#{bucket}/pgbackrest/#{folder}" : "gs://#{bucket}/pgdump/#{inputs['interval'] || 'daily'}/#{folder}/"
  end

  def pg_encryption(inputs) = inputs["method"] == "pgbackrest" ? "Encrypted (AES-256, pgBackRest)" : "Encrypted (age)"

  # Whether a database is in the policy's backups: pgBackRest backs up the whole cluster; pg_dump the ones it names.
  def pg_backed_up?(inputs, database)
    case inputs&.dig("method")
    when "pgbackrest" then true
    when "pg_dump" then Array(inputs["databases"]).include?(database)
    else false
    end
  end

  # A database's 90 days as a small line, with no axes: the Databases table's trend.
  def pg_sparkline(series, width: 90, height: 20)
    points = series.samples
    return "" if points.size < 2

    low, high = points.map(&:bytes).minmax
    span = [ high - low, 1 ].max
    t0, t1 = points.first.taken_at.to_f, points.last.taken_at.to_f
    xy = points.map { |p| "#{(2 + ((p.taken_at.to_f - t0) / [ t1 - t0, 1 ].max * (width - 4))).round(1)},#{(height - 2 - ((p.bytes - low).to_f / span * (height - 4))).round(1)}" }
    tag.svg(tag.polyline(points: xy.join(" "), fill: "none", stroke: "var(--color-primary)", "stroke-width": 1.5, "vector-effect": "non-scaling-stroke"),
            viewBox: "0 0 #{width} #{height}", width:, height:, "aria-hidden": "true", class: "inline-block align-middle")
  end

  # Growth over the window in words: "Steady" under 1% of the size.
  def pg_growth(series)
    change = series.change
    return "Steady" if change.abs < [ series.latest.bytes / 100, 1.megabyte ].max

    size_change(change)
  end

  # The main database's daily size against the disk (or its volume) as the limit (FR-5.5, AC-5.4).
  def pg_disk_chart(database, disk)
    width, height, left, top, bottom = 640, 150, 40, 20, 130
    limit = [ disk.latest.capacity.to_i, database.samples.map(&:bytes).max, 1 ].max.to_f
    t0 = database.first.taken_at.to_f
    span = [ database.latest.taken_at.to_f - t0, 1 ].max
    y = ->(bytes) { (bottom - (bytes / limit * (bottom - top))).round(1) }
    points = database.samples.map { |s| "#{(left + ((s.taken_at.to_f - t0) / span * (width - 10 - left))).round(1)},#{y.(s.bytes)}" }
    label = "#{database.subject} went from #{pg_bytes(database.first.bytes)} to #{pg_bytes(database.latest.bytes)} in #{SizeSample::WINDOW.in_days.to_i} days; " \
            "the #{pg_bytes(disk.latest.capacity)} disk has #{pg_bytes(disk.latest.capacity.to_i - disk.latest.bytes)} free"
    tag.svg(viewBox: "0 0 #{width} #{height}", width: "100%", height:, role: "img", "aria-label": label, class: "pg-chart") do
      safe_join([
        tag.line(x1: left, y1: top, x2: width - 10, y2: top, stroke: "var(--color-fail)", "stroke-dasharray": "4 4"),
        tag.text("Disk: #{pg_bytes(disk.latest.capacity)}, #{pg_bytes(disk.latest.bytes)} used", x: width - 10, y: top - 6, "text-anchor": "end", fill: "var(--color-fail)"),
        tag.line(x1: left, y1: bottom, x2: width - 10, y2: bottom, stroke: "var(--color-line)"),
        tag.text("0", x: left - 6, y: bottom + 4, "text-anchor": "end"),
        tag.text(pg_bytes(limit), x: left - 6, y: top + 4, "text-anchor": "end"),
        tag.polyline(points: points.join(" "), fill: "none", stroke: "var(--color-primary)", "stroke-width": 2),
        tag.text(pg_bytes(database.latest.bytes), x: width - 10, y: y.(database.latest.bytes) - 6, "text-anchor": "end", fill: "var(--color-primary)"),
        tag.text(local_time_words(database.first.taken_at, :date), x: left, y: height - 4),
        tag.text(local_time_words(database.latest.taken_at, :date), x: width - 10, y: height - 4, "text-anchor": "end")
      ])
    end
  end

  # When the disk fills at the window's rate, as the end of "the disk is ...".
  def pg_full_in(disk, now: Time.current)
    return "not estimated yet: that needs a week of samples" if disk.rate.nil?
    return "not filling: it isn't growing" unless disk.full_at
    return "full now" if disk.full_at <= now

    "full in #{distance_of_time_in_words(now, disk.full_at)}"
  end

  # The filesystem holding its data directory (data_dir: /opt/postgres/data on the system disk, or where it was placed on
  # a volume, VOLUME-ROLES): the longest mount that is a prefix of it.
  def pg_data_disk(series, data_dir = "/opt/postgres/data")
    series.select { _1.kind == "filesystem" && "#{data_dir}/".start_with?(_1.subject.delete_suffix("/") + "/") }.max_by { _1.subject.length }
  end

  def pg_recent_runs(instance, limit: 5)
    Run.where(job_type: RECENT_JOB_TYPES, root: instance.tenant).where("parameters->>'instance' = ?", instance.name).order(id: :desc).limit(limit)
  end

  # A run in the Recent runs list, in words.
  def pg_run_title(run)
    case run.job_type
    when "postgres_maintenance" then Runs::PostgresMaintenanceJob.title(run.parameters)
    when "postgres_upgrade" then "Minor upgrade"
    when "backup_now" then "Back up now"
    when "restore" then run.parameters["mode"] == "replace" ? "Replace #{run.parameters['database']}" : "Restore #{run.parameters['database']}"
    else "Restore test"
    end
  end
end
