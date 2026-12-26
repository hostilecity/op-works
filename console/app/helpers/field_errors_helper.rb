# How every form says what is wrong (QA-FORMS): one line in red with a mark, under its field and in place of its hint, and
# the first wrong field has the focus. field_errors_controller.js draws the same line for what the browser finds, and
# takes a line away once its field is changed.
module FieldErrorsHelper
  # A field's attributes: what is wrong with it, if anything, and its hint's id. hint is read after the error.
  def field_error_attributes(problem, id, hint: nil)
    bad = problem.present?
    { "aria-invalid": ("true" if bad), "aria-describedby": [ ("#{id}_error" if bad), hint ].compact.join(" ").presence, autofocus: (true if bad && focus_first_problem) }.compact
  end

  # The line, or a line for each of several. of: the id of what clears it when changed, if not the field itself.
  def field_error(problem, id, of: id, kind: :fail)
    lines = Array(problem).compact_blank
    return if lines.empty?

    tag.div(safe_join(lines.map { field_error_line(_1, kind) }), id: "#{id}_error", class: [ "field-error", ("ask" if kind == :warn) ], data: { of: })
  end

  def field_error_line(words, kind = :fail)
    tag.span(safe_join([ tag.svg(status_mark(kind), width: 18, height: 18, viewBox: "0 0 24 24", "aria-hidden": "true"), tag.span(words) ]))
  end

  # An empty field is asked for in a few words; the check's own words are for a wrong value.
  def ask_if_empty(problem, value, ask) = problem.presence && (value.blank? ? ask : problem)

  # True once: the first field with a problem on the page gets the focus.
  def focus_first_problem = !@problem_focused && (@problem_focused = true)
end
