-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Provider webhooks (Twilio texts and delivery updates, SendGrid email events) arrive with no session.
-- comm.webhook_dealership() says which rooftop one is about, so the API can set app.dealership_id and
-- do everything else under row-level security, like any request.

-- migrate:up
CREATE FUNCTION comm.webhook_dealership(p_provider text, p_message_id uuid, p_provider_message_id text, p_to_phone text)
  RETURNS uuid
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog
AS $$
  SELECT coalesce(
    (SELECT m.dealership_id FROM comm.message m WHERE m.id = p_message_id AND m.provider = p_provider),
    (SELECT m.dealership_id FROM comm.message m WHERE m.provider = p_provider AND m.provider_message_id = p_provider_message_id),
    -- an incoming text: the rooftop whose number it was sent to
    (SELECT s.dealership_id FROM comm.sender_identity s WHERE s.channel = 'sms' AND s.phone_e164 = p_to_phone AND s.is_active)
  )
$$;
REVOKE EXECUTE ON FUNCTION comm.webhook_dealership(text, uuid, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION comm.webhook_dealership(text, uuid, text, text) TO dmsamurai_app;

-- SendGrid → Mail Settings → Signed Event Webhook: the verification key (public; it only checks signatures)
ALTER TABLE comm.settings ADD COLUMN sendgrid_webhook_public_key TEXT;

-- migrate:down
ALTER TABLE comm.settings DROP COLUMN sendgrid_webhook_public_key;
DROP FUNCTION comm.webhook_dealership(text, uuid, text, text);
