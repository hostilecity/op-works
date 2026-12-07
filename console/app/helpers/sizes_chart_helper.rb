# The Sizes card's chart (P5-SIZES): one database's size over the window as a thin line, inline SVG, with a native
# tooltip on each day. Its table view is the "Daily sizes" table under it (and the CSV).
module SizesChartHelper
  WIDTH = 640
  HEIGHT = 160
  PAD = 8

  def size_change(bytes) = bytes.zero? ? "No change" : "#{bytes.negative? ? '−' : '+'}#{number_to_human_size(bytes.abs)}"

  # When a filesystem fills, in words; a database has no limit of its own.
  def fill_estimate(series, now: Time.current)
    return "" unless series.kind == "filesystem"
    return (series.rate.nil? ? "Needs a week of samples" : "Not growing") unless series.full_at
    return "Full now" if series.full_at <= now

    series.full_at > now + 1.year ? "More than a year from now" : "about #{time_ago_in_words(series.full_at)} from now"
  end

  def size_chart(series)
    points = series.samples
    t0 = points.first.taken_at.to_f
    span = [ points.last.taken_at.to_f - t0, 1 ].max
    top = points.map(&:bytes).max.to_f
    top = 1 if top.zero?
    xy = points.map { |p| [ PAD + ((p.taken_at.to_f - t0) / span * (WIDTH - (2 * PAD))), HEIGHT - PAD - (p.bytes / top * (HEIGHT - (2 * PAD))) ] }
    label = "#{series.subject}, size over the last #{SizeSample::WINDOW.in_days.to_i} days, up to #{number_to_human_size(top)}"
    tag.figure(class: "flex flex-col gap-1") do
      safe_join([
        tag.svg(viewBox: "0 0 #{WIDTH} #{HEIGHT}", role: "img", "aria-label": label, class: "w-full", preserveAspectRatio: "none", style: "height: 160px") do
          safe_join([
            tag.line(x1: PAD, y1: HEIGHT - PAD, x2: WIDTH - PAD, y2: HEIGHT - PAD, stroke: "var(--color-line)", "stroke-width": 1),
            tag.polyline(points: xy.map { |x, y| "#{x.round(1)},#{y.round(1)}" }.join(" "), fill: "none", stroke: "var(--color-primary)", "stroke-width": 2,
                         "stroke-linejoin": "round", "vector-effect": "non-scaling-stroke"),
            *points.zip(xy).map { |p, (x, y)| tag.circle(cx: x.round(1), cy: y.round(1), r: 6, fill: "transparent") { tag.title("#{p.taken_at.to_date.to_fs(:long)}: #{number_to_human_size(p.bytes)}") } }
          ])
        end,
        tag.figcaption("#{series.subject}: #{number_to_human_size(points.last.bytes)}, daily. Hover a day for its size.", class: "hint text-xs")
      ])
    end
  end
end
