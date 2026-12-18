# CrmWare (i3m #73): the current state of an Instagram comment of this conversation, read from Meta.
# Only an incoming comment of the conversation can be read; any other id is not found.
class Api::V1::Accounts::Conversations::InstagramCommentsController < Api::V1::Accounts::Conversations::BaseController
  def show
    comment = @conversation.instagram_comment_target(params[:id].to_s)
    return head :not_found if comment.blank?

    state = Instagram::CommentState.new(@conversation.inbox.channel, comment.source_id,
                                        media_id: comment.content_attributes['instagram_media_id']).read
    render json: state.as_json
  end
end
