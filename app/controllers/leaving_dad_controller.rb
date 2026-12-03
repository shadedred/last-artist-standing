# frozen_string_literal: true

# Interstitial shown before following an external link from user content.
class LeavingDadController < ApplicationController
  def index
    @external_link = safe_external_link(params[:external_link])
  end

  private

  # Only plain http(s) URLs may be offered as a link; anything else (e.g. a
  # `javascript:` or `data:` URL in a crafted link) is shown as text only.
  def safe_external_link(link)
    return if link.blank?

    uri = URI.parse(link.to_s.strip)
    uri.to_s if uri.is_a?(URI::HTTP) && uri.host.present?
  rescue URI::InvalidURIError
    nil
  end
end
