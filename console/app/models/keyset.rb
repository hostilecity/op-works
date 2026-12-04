# Newest-first pages of a table, keyed on (a time column, id), with one cursor: before (older than it) or after (newer
# than it). A page costs the same however long the table grows; there are no page numbers or total count. Used by the
# audit log (P1-AUDIT) and Activity's runs (P1-OVERVIEW).
class Keyset
  # Readable: the row's time in UTC to the microsecond, a comma, and its id.
  CURSOR_FORMAT = /\A(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,6})?Z),([1-9]\d{0,17})\z/

  Cursor = Data.define(:at, :id) do
    # A Cursor, or nil when value is not one (malformed, an impossible time, or out of range).
    def self.parse(value)
      match = CURSOR_FORMAT.match(value.to_s) or return nil
      time = Time.iso8601(match[1])
      # Time.iso8601 rolls 30 February over to 2 March; a cursor this page wrote always reads back the same.
      return nil unless time.strftime("%Y-%m-%dT%H:%M:%S") == match[1][0, 19]

      new(at: time, id: Integer(match[2], 10))
    rescue ArgumentError
      nil
    end

    def to_param = "#{at.utc.strftime('%Y-%m-%dT%H:%M:%S.%6N')}Z,#{id}"
  end

  # records: newest first. newer and older: the cursor parameters for the neighbouring pages, or nil.
  Page = Data.define(:records, :newer, :older)

  # scope: the filtered rows, in any order. before and after: the cursor parameters as given.
  def initialize(scope, column:, per_page:, before: nil, after: nil)
    @scope = scope
    @column = column
    @per_page = per_page
    @before = before.presence
    @after = after.presence
    @table = scope.klass.arel_table
    @newest_first = [ @table[column].desc, @table[:id].desc ]
    @oldest_first = [ @table[column].asc, @table[:id].asc ]
  end

  # The cursor parameter was present but is not a valid position: malformed, tampered with, or both before and after
  # at once. The page then starts from the newest row.
  def invalid_cursor?
    return false if @before.nil? && @after.nil?

    (@before && @after) || cursor.nil?
  end

  def page
    if !invalid_cursor? && @after
      newer_page(cursor)
    else
      older_page(invalid_cursor? ? nil : cursor)
    end
  end

  private

  def cursor = (@cursor = defined?(@cursor) ? @cursor : Cursor.parse(@before || @after))

  def of(record) = Cursor.new(at: record.public_send(@column), id: record.id)

  # Rows whose (time, id) compares to position's by node (LessThan, GreaterThan, GreaterThanOrEqual): one row comparison,
  # which the (time, id) index answers.
  def compared(node, at, id)
    key = Arel::Nodes::Grouping.new([ @table[@column], @table[:id] ])
    value = Arel::Nodes::Grouping.new([ Arel::Nodes.build_quoted(at, @table[@column]), Arel::Nodes.build_quoted(id, @table[:id]) ])
    @scope.where(node.new(key, value))
  end

  # Rows older than the cursor (or the newest), newest first.
  def older_page(position)
    rows = position ? compared(Arel::Nodes::LessThan, position.at, position.id) : @scope
    rows = rows.order(*@newest_first).limit(@per_page + 1).to_a
    records = rows.first(@per_page)
    Page.new(records:, newer: position && newer_link(records, position), older: rows.size > @per_page ? { before: of(records.last).to_param } : nil)
  end

  # The way back from a page reached with a cursor: the rows newer than its first, or, from a cursor past the oldest
  # row (only a hand-made link), the first page.
  def newer_link(records, position)
    if records.any?
      first = records.first
      { after: of(first).to_param } if compared(Arel::Nodes::GreaterThan, first.public_send(@column), first.id).exists?
    elsif compared(Arel::Nodes::GreaterThanOrEqual, position.at, position.id).exists?
      {}
    end
  end

  # Rows newer than the cursor, newest first. When they reach the newest row this is the first page, so going back
  # always ends on a full first page.
  def newer_page(position)
    rows = compared(Arel::Nodes::GreaterThan, position.at, position.id).order(*@oldest_first).limit(@per_page + 1).to_a
    return older_page(nil) if rows.size <= @per_page

    records = rows.first(@per_page).reverse
    Page.new(records:, newer: { after: of(records.first).to_param }, older: { before: of(records.last).to_param })
  end
end
