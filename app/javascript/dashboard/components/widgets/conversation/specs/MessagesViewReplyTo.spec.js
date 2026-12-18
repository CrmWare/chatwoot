import MessagesView from '../MessagesView.vue';

// CrmWare (i3m #73): the reply-to support MessagesView hands to the message list.
describe('MessagesView inboxSupportsReplyTo', () => {
  const supportFor = ({ channelType, chat }) =>
    MessagesView.computed.inboxSupportsReplyTo.call({
      channelType,
      currentChat: chat,
      is360DialogWhatsAppChannel: false,
      isAnInstagramCommentConversation:
        channelType === 'Channel::Instagram' &&
        chat.additional_attributes?.type === 'instagram_comment',
      inboxHasFeature: feature =>
        ({
          replyTo: ['Channel::WebWidget'],
          replyToOutgoing: ['Channel::WebWidget'],
        })[feature]?.includes(channelType) ?? false,
    });

  it('offers reply-to over incoming comments in an Instagram comment conversation', () => {
    expect(
      supportFor({
        channelType: 'Channel::Instagram',
        chat: { additional_attributes: { type: 'instagram_comment' } },
      })
    ).toEqual({ incoming: true, outgoing: false, instagramComments: true });
  });

  it('keeps Instagram DMs without reply-to', () => {
    expect(
      supportFor({
        channelType: 'Channel::Instagram',
        chat: { additional_attributes: {} },
      })
    ).toEqual({ incoming: false, outgoing: false });
  });

  it('keeps other inboxes as they were', () => {
    expect(supportFor({ channelType: 'Channel::WebWidget', chat: {} })).toEqual(
      { incoming: true, outgoing: true }
    );
  });
});
