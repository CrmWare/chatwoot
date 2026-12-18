# CrmWare (i3m #73): the current state of an Instagram comment, read from Meta.
#   visivel | escondido - the comment exists; criado_em is its creation time
#   apagado             - two reads in a row did not find it (code 100, subcode 33) and a control read
#                         of the post's comments with the same token works: 100/33 also means a missing
#                         permission, which the control read would hit too
#   indisponivel        - anything else; never taken as apagado
# Logs carry the error code only, never the Meta error text.
class Instagram::CommentState
  Result = Struct.new(:estado, :criado_em) do
    def as_json(*)
      { estado: estado, criado_em: criado_em&.utc&.iso8601 }
    end
  end

  NOT_FOUND_CODE = 100
  NOT_FOUND_SUBCODE = 33

  def initialize(channel, comment_id, media_id: nil)
    @channel = channel
    @comment_id = comment_id
    @media_id = media_id
  end

  def read
    first = fetch
    return first unless first == :not_found

    second = fetch
    return second unless second == :not_found

    comments_readable? ? Result.new('apagado', nil) : unavailable(nil, 0)
  end

  private

  def fetch
    response = HTTParty.get("#{@channel.base_uri}/#{@comment_id}",
                            query: { fields: 'hidden,timestamp', access_token: @channel.access_token }, timeout: 10)
    parsed = response.parsed_response
    return found(parsed) if found?(response, parsed)
    return :not_found if not_found?(parsed)

    unavailable(parsed.is_a?(Hash) ? parsed.dig('error', 'code') : nil, response.code.to_i)
  rescue StandardError => e
    Rails.logger.warn("Instagram comment state unavailable: #{e.class}")
    Result.new('indisponivel', nil)
  end

  def comments_readable?
    return false if @media_id.blank?

    response = HTTParty.get("#{@channel.base_uri}/#{@media_id}/comments",
                            query: { fields: 'id', limit: 1, access_token: @channel.access_token }, timeout: 10)
    parsed = response.parsed_response
    response.success? && parsed.is_a?(Hash) && parsed['error'].blank?
  rescue StandardError => e
    Rails.logger.warn("Instagram comment state unavailable: control read #{e.class}")
    false
  end

  def found?(response, parsed)
    response.success? && parsed.is_a?(Hash) && parsed['error'].blank? && parsed['id'].present?
  end

  def found(parsed)
    Result.new(parsed['hidden'] == true ? 'escondido' : 'visivel', parse_time(parsed['timestamp']))
  end

  def not_found?(parsed)
    parsed.is_a?(Hash) && parsed.dig('error', 'code') == NOT_FOUND_CODE && parsed.dig('error', 'error_subcode') == NOT_FOUND_SUBCODE
  end

  def unavailable(code, http_status)
    Rails.logger.warn("Instagram comment state unavailable: error_code #{code if code.is_a?(Integer)} http #{http_status}")
    Result.new('indisponivel', nil)
  end

  def parse_time(value)
    return if value.blank?

    Time.zone.parse(value.to_s)&.utc
  rescue ArgumentError
    nil
  end
end
