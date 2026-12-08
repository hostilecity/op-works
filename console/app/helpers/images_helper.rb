module ImagesHelper
  # As the list shows it (mockup images.html): Default, In use, Candidate or Retired once built (FR-3.3).
  def image_status(image, default:, used:)
    return image_state(image) unless image.built?
    return status(:ok, "Default") if default&.id == image.id
    return tag.span("Retired", class: "hint") if image.retired?
    return status(:ok, "In use") if used.to_i.positive?

    image.promoted_at ? tag.span("Built", class: "hint") : status(:warn, "Candidate")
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
    repository = Integration.for("github").settings["repository"].to_s
    return nil unless sha.to_s.match?(/\A\h{40}\z/) && repository.match?(%r{\A[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\z})

    "https://github.com/#{repository}/commit/#{sha}"
  end
end
