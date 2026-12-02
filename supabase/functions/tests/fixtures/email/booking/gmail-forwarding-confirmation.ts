// C.6: the email Gmail sends to a new forwarding address. Synthetic: the link token and code are invented.
export interface GmailConfirmationFixture {
  name: string;
  from: string;
  subject: string;
  text: string;
  html?: string;
  expect: { code: string | null; link: string; account: string | null };
}

const LINK =
  "https://mail-settings.google.com/mail/vf-%5BANGjdJ_EXAMPLEexampleEXAMPLEexample0000-AAAA_bbbb1111%5D-CCCCddddEEEEffff2222GGGG";

const fixture: GmailConfirmationFixture = {
  name: "gmail-forwarding-confirmation",
  from: "Gmail Team <forwarding-noreply@google.com>",
  subject: "(#482913675) Gmail Forwarding Confirmation - Receive Mail from asha.example@example.com",
  text: `asha.example@example.com has requested to automatically forward mail to your email address trips+abcdefghjk@in.airbourne.voylark.com.
Confirmation code: 482913675

To allow asha.example@example.com to automatically forward mail to your address, please click the link below to confirm the request:

${LINK}

If you click the link and it appears to be broken, please copy and paste it into a new browser window. If you aren't able to access the link, you can send the confirmation code 482913675 to asha.example@example.com.

Thanks for using Gmail!

Sincerely,

The Gmail Team

If you do not approve of this request, no further action is required. asha.example@example.com cannot automatically forward messages to your email address unless you confirm the request by clicking the link above. If you accidentally clicked the link, but you do not want to allow asha.example@example.com to automatically forward messages to your address, click this link to cancel this verification:
https://mail-settings.google.com/mail/uf-%5BANGjdJ_EXAMPLEexampleEXAMPLEexample0000-AAAA_bbbb1111%5D-CCCCddddEEEEffff2222GGGG

To learn more about why you might have received this message, please visit: http://support.google.com/mail/bin/answer.py?answer=184973.

Please do not respond to this message. If you'd like to contact the Google.com Team, please log in to your account and click 'Help' at the top of any page. Then, click 'Contact Us' along the bottom of the Help Center.
`,
  expect: { code: "482913675", link: LINK, account: "as•••@example.com" },
};
export default fixture;
