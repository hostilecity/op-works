# Where NetworkMap's cards and lines go (OVERVIEW-V2), worked out here so the page needs no script. Three lanes with a
# gutter between each two; a lane's cards in rows, ordered so that tenants that reach each other are near.
#
# A line never crosses a card, by where it may go: within a gutter; down the gap between two cards of a lane that follow
# each other; or, from Public to Private, across Protected in the gap under a row. Lines may cross each other.
#
# drawn? is false when it no longer reads well (more than MAX_ROWS in a lane, or a line's ports with no room to be
# read): the page then shows the cards alone, each with its words.
class NetworkMap::Drawing
  LANE = 296
  PITCH = 376
  PAD = 16
  CARD = LANE - (PAD * 2)
  HEIGHT = 88
  TOP = 56
  ROW = 140
  WIDTH = (PITCH * 2) + LANE
  # A line stops short of the card it reaches, for its arrowhead.
  TIP = 9
  MAX_ROWS = 6
  MIN_ROWS = 3

  Box = Data.define(:card, :lane, :row) do
    def left = (lane * PITCH) + PAD
    def right = left + CARD
    def top = TOP + (row * ROW)
    def middle = top + (HEIGHT / 2)
    def center = left + (CARD / 2)
  end
  # keys: the two cards'. path: an SVG path. ends: whether it has an arrowhead at its [start, end]. label: its ports, at
  # x and y.
  Line = Data.define(:keys, :path, :ends, :label, :x, :y)
  Label = Data.define(:x, :y, :width) do
    def hits?(other) = (x - other.x).abs < ((width + other.width) / 2) + 4 && (y - other.y).abs < 22

    def left = x - (width / 2)

    def right = x + (width / 2)
  end
  # there and back: the ports each way; back is nil when only one reaches the other.
  Pair = Data.define(:from, :to, :there, :back) do
    def both = !back.nil?
  end

  def initialize(lanes, reaches)
    @lanes = lanes.values
    @pairs = pairs(reaches)
    @rows = arrange
  end

  def boxes = (@boxes ||= @rows.each_with_index.flat_map { |cards, lane| cards.each_with_index.map { |card, row| Box.new(card:, lane:, row:) } })

  def height = TOP + ([ rows, MIN_ROWS ].max * ROW) - (ROW - HEIGHT) + 20

  def rows = @rows.map(&:size).max.to_i

  def lines = (@lines ||= rows > MAX_ROWS ? [] : draw)

  def drawn? = rows <= MAX_ROWS && lines.none? { _1.x.nil? }

  # The ports a line has room for.
  def self.label(ports)
    said = ports.join(", ")
    ports.size <= 2 && said.length <= 11 ? said : "#{ports.size} #{'port'.pluralize(ports.size)}"
  end

  # A line's: its ports, and which way each go when the two ways differ, as "→5432 ←443", or how many each way when
  # that is too wide for a gutter.
  def self.words(pair, a, b)
    return label(pair.there) if pair.back.nil? || pair.back == pair.there

    there, back = a.lane == b.lane ? %w[↓ ↑] : %w[→ ←]
    there, back = back, there if ([ a.lane, a.row ] <=> [ b.lane, b.row ]).positive?
    said = [ pair.there, pair.back ].map { label(_1) }
    said.sum(&:length) > 8 ? "#{there}#{pair.there.size} #{back}#{pair.back.size} ports" : "#{there}#{said.first} #{back}#{said.last}"
  end

  # A label's pill: its words and room beside them. An arrow is as wide as two figures.
  def self.width(words) = ((words.length + words.count("→←↓↑")) * 6) + 18

  private

  # One for each two cards, with an arrowhead at both ends when each reaches the other.
  def pairs(reaches)
    reaches.group_by { [ _1.from, _1.to ].sort }.values.map do |both|
      Pair.new(from: both.first.from, to: both.first.to, there: both.first.ports, back: both.second&.ports)
    end
  end

  # Swaps of two rows are tried in each lane, and in several at once.
  SWAPPED = [ 0, 1, 2 ].then { |lanes| (1..3).flat_map { lanes.combination(_1).to_a } }.freeze

  # The lanes' cards in order: those with lines first, by name, then each swap that shortens the lines, until none
  # does. The same tenants and rules always come out the same.
  def arrange
    joined = @pairs.flat_map { [ _1.from, _1.to ] }.to_set
    lanes = @lanes.map { |cards| cards.sort_by { |card| [ joined.include?(card.key) ? 0 : 1, card.name, card.key ] } }
    return lanes if lanes.map(&:size).max.to_i > MAX_ROWS

    best = cost(lanes)
    loop do
      better = false
      (0...lanes.map(&:size).max.to_i).to_a.combination(2).to_a.product(SWAPPED) do |(a, b), which|
        cards = lanes.values_at(*which)
        next unless cards.all? { _1.size > b }

        swap = -> { cards.each { |lane| lane[a], lane[b] = lane[b], lane[a] } }
        swap.call
        now = cost(lanes)
        now < best - 0.0001 ? (best, better = now, true) : swap.call
      end
      break lanes unless better
    end
  end

  # How long the lines are, in rows. Two cards of a lane that don't follow each other cost more, as their line goes round;
  # an unjoined card above a joined one costs a little, so those sink.
  def cost(lanes)
    at = lanes.each_with_index.with_object({}) { |(cards, lane), all| cards.each_with_index { |card, row| all[card.key] = [ lane, row ] } }
    @pairs.sum do |pair|
      (lane, row), (other, across) = at.values_at(pair.from, pair.to)
      apart = (row - across).abs
      (lane == other && apart > 1 ? apart + 2 : apart) + ((row + across) * 0.01)
    end
  end

  def draw
    at = boxes.index_by { _1.card.key }
    routes = @pairs.map { |pair| [ pair, *at.values_at(pair.from, pair.to) ] }
    @levels = levels(routes)
    ends = edges(routes)
    labels = []
    # The straight ones first, as their labels have one place.
    routes.sort_by { |pair, a, b| [ stacked?(a, b) ? 0 : 1, (a.lane - b.lane).abs, a.lane, a.row, b.row, pair.to ] }.map do |pair, a, b|
      path, spots = route(pair, a, b, ends)
      label = self.class.words(pair, a, b)
      place = room(label, spots, labels)
      labels << place if place
      Line.new(keys: [ pair.from, pair.to ], path:, ends: [ pair.both, true ], label:, x: place&.x, y: place&.y)
    end
  end

  def stacked?(a, b) = a.lane == b.lane && (a.row - b.row).abs == 1

  # Where each line leaves a card's side: spread down it, in the order of how high they go next.
  def edges(routes)
    sides = Hash.new { |all, key| all[key] = [] }
    routes.each do |pair, a, b|
      next if stacked?(a, b)

      sides[[ a, side(a, b) ]] << [ heading(pair, b), pair ]
      sides[[ b, side(b, a) ]] << [ heading(pair, a), pair ]
    end
    sides.each_with_object({}) do |((box, _), all), ends|
      gap = [ 32, (HEIGHT - 24) / [ all.size - 1, 1 ].max ].min
      all.sort_by { |height, pair| [ height, pair.from, pair.to ] }.each_with_index { |(_, pair), i| ends[[ box, pair ]] = box.middle + ((i - ((all.size - 1) / 2.0)) * gap).round }
    end
  end

  # The height a line goes to first: its level across Protected, else the other card.
  def heading(pair, other) = @levels.fetch(pair, other.middle)

  # The side a line leaves by: towards the other lane; within a lane, the gutter beside it.
  def side(box, other)
    return box.lane == 2 ? :left : :right if box.lane == other.lane

    other.lane > box.lane ? :right : :left
  end

  # [the path, where its label may go].
  def route(pair, a, b, ends)
    if stacked?(a, b) then down(pair, a, b)
    elsif a.lane == b.lane then around(pair, a, ends[[ a, pair ]], ends[[ b, pair ]])
    elsif (a.lane - b.lane).abs == 1 then over(pair, a, b, ends[[ a, pair ]], ends[[ b, pair ]])
    else across(pair, a, b, ends[[ a, pair ]], ends[[ b, pair ]])
    end
  end

  def down(pair, a, b)
    way = b.row <=> a.row
    from, to = way.positive? ? [ a.top + HEIGHT, b.top ] : [ a.top, b.top + HEIGHT ]
    [ "M#{a.center} #{from + (pair.both ? way * TIP : 0)}V#{to - (way * TIP)}", [ [ a.center, ((from + to) / 2) - (way * 5) ] ] ]
  end

  # Out into the gutter and back to the same lane.
  def around(pair, box, from, to)
    way = box.lane == 2 ? -1 : 1
    edge = way.positive? ? box.right : box.left
    curve([ edge + (pair.both ? way * TIP : 0), from ], [ edge + (way * 74), from ], [ edge + (way * 74), to ], [ edge + (way * TIP), to ])
  end

  def over(pair, a, b, from, to)
    way = b.lane <=> a.lane
    start, stop = way.positive? ? [ a.right, b.left ] : [ a.left, b.right ]
    middle = (start + stop) / 2
    curve([ start + (pair.both ? way * TIP : 0), from ], [ middle, from ], [ middle, to ], [ stop - (way * TIP), to ])
  end

  # A gutter, the gap under a row of Protected, and the other gutter.
  def across(pair, a, b, from, to)
    way = b.lane <=> a.lane
    level = @levels.fetch(pair)
    near, far = way.positive? ? [ PITCH + PAD, PITCH + PAD + CARD ] : [ PITCH + PAD + CARD, PITCH + PAD ]
    start, stop = way.positive? ? [ a.right, b.left ] : [ a.left, b.right ]
    out, back = (start + near) / 2, (far + stop) / 2
    first, spots = curve([ start + (pair.both ? way * TIP : 0), from ], [ out, from ], [ out, level ], [ near, level ])
    last, more = curve([ far, level ], [ back, level ], [ back, to ], [ stop - (way * TIP), to ])
    level_spots = [ 0.5, 0.25, 0.75, 0.12, 0.88 ].map { [ (near + ((far - near) * _1)).round, level ] }
    [ "#{first}H#{far}#{last.sub(/\AM\S+ \S+?(?=C)/, '')}", level_spots + spots + more ]
  end

  # The height at which each line from Public to Private, or back, crosses Protected: up to three to a gap.
  def levels(routes)
    used = Hash.new(0)
    routes.select { |_, a, b| (a.lane - b.lane).abs == 2 }.sort_by { |pair, a, b| [ a.row + b.row, pair.from, pair.to ] }.to_h do |pair, a, b|
      row = gap_between(a, b, used)
      used[row] += 1
      [ pair, TOP + (row * ROW) + HEIGHT + 26 + [ 0, -12, 12 ][(used[row] - 1) % 3] ]
    end
  end

  # The gap to cross Protected by: one with room for one more, the nearest, or the next to it when a line goes down that.
  def gap_between(a, b, used)
    (0..([ rows, MIN_ROWS ].max - 2)).min_by { |row| [ used[row] / 3, (row - ((a.row + b.row) / 2.0)).abs + (stacked_rows.include?(row) ? 0.75 : 0) ] }
  end

  # The rows of Protected with a line down to the next.
  def stacked_rows
    @stacked_rows ||= begin
      at = boxes.select { _1.lane == 1 }.to_h { [ _1.card.key, _1.row ] }
      @pairs.filter_map { |pair| at.values_at(pair.from, pair.to).then { |one, other| [ one, other ].min if one && other && (one - other).abs == 1 } }.to_set
    end
  end

  # A curve from a to d, and the points along it, its middle first.
  def curve(a, b, c, d)
    spots = [ 0.5, 0.4, 0.6, 0.3, 0.7, 0.22, 0.78 ].map do |t|
      weights = [ (1 - t)**3, 3 * t * ((1 - t)**2), 3 * t * t * (1 - t), t**3 ]
      [ 0, 1 ].map { |axis| [ a, b, c, d ].each_with_index.sum { |point, i| point[axis] * weights[i] }.round }
    end
    [ "M#{a.join(' ')}C#{b.join(' ')} #{c.join(' ')} #{d.join(' ')}", spots ]
  end

  # The first place where the label covers no card and no other label, or nil.
  def room(words, spots, taken)
    spots.lazy.map { |x, y| Label.new(x:, y:, width: self.class.width(words)) }.find do |label|
      taken.none? { label.hits?(_1) } && boxes.none? { label.right > _1.left && label.left < _1.right && label.y + 10 > _1.top && label.y - 10 < _1.top + HEIGHT }
    end
  end
end
