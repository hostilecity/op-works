# The page that asks for a code without the dialog's script (CODE-DIALOG).
module SecondFactorsHelper
  # The fields it carries back (SecondFactorRequired), as hidden fields named as the form had them.
  def second_factor_carried(value, name = nil)
    case value
    when Hash then safe_join(value.map { |key, inner| second_factor_carried(inner, name ? "#{name}[#{key}]" : key) })
    when Array then safe_join(value.map { |inner| second_factor_carried(inner, "#{name}[]") })
    else hidden_field_tag(name, value, id: nil)
    end
  end
end
