/*
# Parent order actions: safe cancel and exchange requests via a function

1. Short description
Parents need to cancel an order (while it is still new) and request an
exchange (drop the item at the school desk). Instead of letting the browser
update order rows directly, this migration creates a server-side function
`parent_update_order` that checks who is calling and which status change is
allowed. The direct-update policy for parents is removed.

2. New Functions
- `parent_update_order(p_order_id uuid, p_status text)`
  SECURITY DEFINER, search_path pinned. The caller must be the order's own
  parent (matched by signed-in user id, or by the parent email on the order).
  Allowed changes only:
  - 'cancelled' - only while the order status is still 'new'.
  - 'exchange_requested' - while the order is active (not delivered-complete,
    not already cancelled/exchange). Any other change is rejected.
  Executable only by signed-in parents.

3. Security changes
- Drop the previous parent UPDATE policy on `orders` (it allowed any parent
  status rewrite as long as the new value was 'exchange_requested').
- Revoke the direct UPDATE grant on `orders` from authenticated. Status
  changes by parents now go only through the validated function; the supplier
  dashboard keeps its own owner policy.

4. Important Notes
- Owner (supplier) dashboard status updates are unaffected - they use the
  separate owner policy granted in the previous migration.
*/

DROP POLICY IF EXISTS "orders_update_exchange_own" ON public.orders;

REVOKE UPDATE ON public.orders FROM authenticated;

CREATE OR REPLACE FUNCTION public.parent_update_order(p_order_id uuid, p_status text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_order record;
BEGIN
  IF p_status NOT IN ('cancelled', 'exchange_requested') THEN
    RAISE EXCEPTION 'Change not allowed';
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = p_order_id
    AND (
      user_id = auth.uid()
      OR (parent_email IS NOT NULL AND parent_email = (SELECT email FROM auth.users WHERE id = auth.uid()))
    );

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found';
  END IF;

  IF p_status = 'cancelled' AND v_order.status <> 'new' THEN
    RAISE EXCEPTION 'This order can no longer be cancelled';
  END IF;

  IF p_status = 'exchange_requested'
     AND v_order.status NOT IN ('new','confirmed','preparing','ready_school_desk','out_for_delivery','delivered') THEN
    RAISE EXCEPTION 'Exchange is not available for this order';
  END IF;

  UPDATE public.orders SET status = p_status WHERE id = p_order_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.parent_update_order(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.parent_update_order(uuid, text) TO authenticated;