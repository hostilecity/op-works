module ImagesHelper
  # A build's tile, by its status: in use, waiting for its approval or being built, no longer used, or failed.
  TILES = { ok: :grn, wait: :blu, run: :blu, off: :gry, bad: :red }.freeze

  # A build's name beside its family's: debian13-2026-w48 as 2026-w48. Its page has it whole.
  def image_name(image) = image.version.delete_prefix("#{image.family}-")

  # Its status in the list (NEW-LOOK; mockup images-v3.html): [the mark's kind, its words, why, or nil]. default: its
  # family's. One that passed every gate waits for its approval (FR-3.3) until a newer one is in use.
  def image_row_status(image, default:)
    case image.state
    when "building" then return [ :run, "Being built", nil ]
    when "failed" then return [ :bad, "Failed", image.failure.to_s.truncate(120).upcase_first ]
    end
    return [ :ok, "In use for new instances", nil ] if default&.id == image.id
    return [ :off, "Retired", nil ] if image.retired?
    return [ :off, "Replaced", nil ] if image.promoted_at

    default.nil? || image.built_at > default.built_at ? [ :wait, "Ready to approve", nil ] : [ :off, "Not approved", nil ]
  end

  # The day of a build: Today, Yesterday, its weekday within a week, else the date; whole on hover. Days are UTC.
  def image_day(time)
    day, today = time.utc.to_date, Time.current.utc.to_date
    words = case today - day
    when 0 then "Today"
    when 1 then "Yesterday"
    when 2..6 then day.strftime("%A")
    else day.strftime(day.year == today.year ? "%-d %B" : "%-d %B %Y")
    end
    tag.time(words, datetime: time.utc.iso8601, title: clock(time))
  end

  # An image's state as a status chip (mockup images.html).
  def image_state(image)
    case image.state
    when "built" then status(:ok, "Built")
    when "failed" then status(:fail, "Failed")
    else status(:warn, "Building")
    end
  end

  # The commit an image was built from, on GitHub: from the configured repository and the recorded commit, never a URL
  # from elsewhere (as pull_request_url).
  def commit_url(sha)
    repository = Integrations::GithubApp.repository
    return nil unless sha.to_s.match?(/\A\h{40}\z/) && repository.match?(%r{\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z})

    "https://github.com/#{repository}/commit/#{sha}"
  end
end
