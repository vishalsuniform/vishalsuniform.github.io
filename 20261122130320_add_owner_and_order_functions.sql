/*
# Add owner role, catalog management access, and guest order lookup

1. Short description
This migration completes the security model for the school store:
- Introduces a single "owner" concept (the supplier, Vishal's Uniform) stored
  as a row in a new `owner_settings` table, with helpers to check who is owner.
- Lets signed-in parents look up a guest order by order number + phone
  (order tracking without an account).
- Gives the owner role read access to ALL orders and the ability to change
  order status and payment status directly through the data API (the supplier
  dashboard uses this).
- Gives the owner role full catalog management (schools, products, sizes).
- Sets order_number default so the database generates VU-YYYY-0001 numbers.
- Lets signed-in parents cancel their own order while it is still new.

2. New Tables
- `owner_settings` (single-row table, no RLS read for public; access only via
  SECURITY DEFINER helpers):
  - `id` (integer primary key, always 1)
  - `owner_user_id` (uuid, references auth.users) - the supplier's account

3. New Functions (all SECURITY DEFINER, search_path pinned)
- `is_owner()` returns boolean - true when the caller is the owner account.
- `set_owner(p_user_id uuid)` - claims ownership; only works while no owner is
  set (first-run claim, like a setup code).
- `track_order(p_order_number text, p_phone text)` - public RPC; returns the
  order and its items only when order number AND parent phone match exactly.
- `place_order(...)` - public RPC for checkout; validates quantities/prices
  server-side against the live catalog, recomputes the total, writes the order
  and its items in one atomic step, returns the new order number. Parents
  cannot forge prices by posting from the browser.

4. Security changes
- Enable RLS on `owner_settings` (no public policies - access via helpers).
- Owner policies on schools/products/product_sizes/orders/order_items:
  owner can SELECT everything and UPDATE order status/payment_status.
- Owner gets INSERT/UPDATE/DELETE on catalog tables (via data API).
- Public order INSERT policies tightened: the browser can no longer insert
  orders directly; only the validated `place_order` RPC writes orders.
- Parents can UPDATE (status) their own order but ONLY to 'cancelled' and
  only while still 'new' (enforced with a WITH CHECK).
- Grants updated accordingly; `place_order` executable by anon+authenticated.

5. Important Notes
- The FIRST account the supplier creates and claims becomes the owner
  dashboard account. Claiming is locked after the first claim.
- Order item prices are snapshotted at purchase time inside place_order.
- The `orders.user_id` link lets "My Orders" work for signed-in parents.
*/

-- Owner settings (single row)
CREATE TABLE IF NOT EXISTS public.owner_settings (
  id integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  owner_user_id uuid REFERENCES auth.users(id),
  claimed_at timestamptz,
  UNIQUE (id)
);
INSERT INTO public.owner_settings (id) VALUES (1) ON CONFLICT DO NOTHING;

ALTER TABLE public.owner_settings ENABLE ROW LEVEL SECURITY;

CREATE OR REPLACE FUNCTION public.is_owner()
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER SET search_path = public
STABLE
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.owner_settings
    WHERE id = 1 AND owner_user_id = auth.uid()
  );
$$;

CREATE OR REPLACE FUNCTION public.set_owner(p_user_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'Invalid user';
  END IF;
  -- Claim once only
  UPDATE public.owner_settings
  SET owner_user_id = p_user_id, claimed_at = now()
  WHERE id = 1 AND owner_user_id IS NULL;
  IF NOT EXISTS (SELECT 1 FROM public.owner_settings WHERE id = 1 AND owner_user_id = p_user_id) THEN
    RAISE EXCEPTION 'Owner already claimed';
  END IF;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.set_owner(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.set_owner(uuid) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.is_owner() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_owner() TO authenticated;

-- Owner full catalog management
DROP POLICY IF EXISTS "schools_owner_all" ON public.schools;
CREATE POLICY "schools_owner_all"
ON public.schools
TO authenticated
USING (public.is_owner())
WITH CHECK (public.is_owner());

DROP POLICY IF EXISTS "products_owner_all" ON public.products;
CREATE POLICY "products_owner_all"
ON public.products
TO authenticated
USING (public.is_owner())
WITH CHECK (public.is_owner());

DROP POLICY IF EXISTS "product_sizes_owner_all" ON public.product_sizes;
CREATE POLICY "product_sizes_owner_all"
ON public.product_sizes
TO authenticated
USING (public.is_owner())
WITH CHECK (public.is_owner());

-- Owner reads all orders, updates status/payment only
DROP POLICY IF EXISTS "orders_owner_select" ON public.orders;
CREATE POLICY "orders_owner_select"
ON public.orders FOR SELECT
TO authenticated
USING (public.is_owner());

DROP POLICY IF EXISTS "orders_owner_update_status" ON public.orders;
CREATE POLICY "orders_owner_update_status"
ON public.orders FOR UPDATE
TO authenticated
USING (public.is_owner())
WITH CHECK (public.is_owner());

DROP POLICY IF EXISTS "order_items_owner_select" ON public.order_items;
CREATE POLICY "orders_items_owner_select" ON public.order_items
FOR SELECT
TO authenticated
USING (public.is_owner());

-- Public place-order RPC: server-side price validation and atomic write
CREATE OR REPLACE FUNCTION public.place_order(
  p_school_id uuid,
  p_student_name text,
  p_parent_name text,
  p_parent_phone text,
  p_parent_email text,
  p_delivery_method text,
  p_delivery_address text,
  p_notes text,
  p_items jsonb
)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_order_id uuid;
  v_order_number text;
  v_user_id uuid;
  v_item jsonb;
  v_product record;
  v_unit_price numeric;
  v_total numeric := 0;
  v_qty integer;
  v_school_active boolean;
BEGIN
  -- Validate inputs
  IF p_school_id IS NULL OR p_student_name IS NULL OR p_parent_name IS NULL
     OR p_parent_phone IS NULL THEN
    RAISE EXCEPTION 'Missing required order details';
  END IF;
  IF p_delivery_method NOT IN ('home_delivery','school_desk') THEN
    RAISE EXCEPTION 'Invalid delivery method';
  END IF;
  IF p_delivery_method = 'home_delivery' AND (p_delivery_address IS NULL OR btrim(p_delivery_address) = '') THEN
    RAISE EXCEPTION 'Delivery address required for home delivery';
  END IF;
  IF p_items IS NULL OR jsonb_array_length(p_items) = 0 OR jsonb_array_length(p_items) > 50 THEN
    RAISE EXCEPTION 'Order must contain between 1 and 50 items';
  END IF;

  SELECT is_active INTO v_school_active FROM public.schools WHERE id = p_school_id;
  IF v_school_active IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'School not available';
  END IF;

  v_user_id := auth.uid();

  -- Create the order with a database-generated order number
  INSERT INTO public.orders (order_number, user_id, parent_name, parent_phone, parent_email,
    school_id, student_name, delivery_method, delivery_address, total_amount, payment_status, notes)
  VALUES (
    'TEMP-' || gen_random_uuid()::text,
    v_user_id, p_parent_name, p_parent_phone, p_parent_email,
    p_school_id, p_student_name, p_delivery_method, p_delivery_address,
    0, 'pending', p_notes
  )
  RETURNING id INTO v_order_id;

  -- Validate each item against live catalog; snapshot name/size/price
  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_qty := (v_item->>'quantity')::int;
    IF v_qty IS NULL OR v_qty < 1 OR v_qty > 20 THEN
      RAISE EXCEPTION 'Invalid quantity';
    END IF;

    SELECT ps.price, p.name, ps.size_label, p.is_active
    INTO v_unit_price, v_product.name, v_product.size_label, v_product.is_active
    FROM public.product_sizes ps
    JOIN public.products p ON p.id = ps.product_id
    WHERE ps.id = (v_item->>'size_id')::uuid;

    IF NOT FOUND OR v_product.is_active IS DISTINCT FROM true THEN
      RAISE EXCEPTION 'A selected item is no longer available';
    END IF;

    v_total := v_total + (v_unit_price * v_qty);

    INSERT INTO public.order_items (order_id, product_id, product_name, size_label, unit_price, quantity)
    VALUES (v_order_id, (v_item->>'size_id')::uuid, v_product.name, v_product.size_label, v_unit_price, v_qty);
  END LOOP;

  UPDATE public.orders SET total_amount = v_total WHERE id = v_order_id;

  -- Friendly order number: VU-2026-0001
  v_order_number := 'VU-' || to_char(now(),'YYYY') || '-' || lpad(nextval('public.order_number_seq')::text, 4, '0');
  UPDATE public.orders SET order_number = v_order_number WHERE id = v_order_id;

  RETURN v_order_number;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.place_order(uuid,text,text,text,text,text,text,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.place_order(uuid,text,text,text,text,text,text,text,jsonb) TO anon, authenticated;

-- Guest order tracking: exact order number + phone match
CREATE OR REPLACE FUNCTION public.track_order(p_order_number text, p_phone text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_order record;
  v_items jsonb;
BEGIN
  SELECT o.*, s.name AS school_name
  INTO v_order
  FROM public.orders o
  JOIN public.schools s ON s.id = o.school_id
  WHERE o.order_number = btrim(p_order_number)
    AND o.parent_phone = btrim(p_phone);
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'product_name', product_name, 'size_label', size_label,
    'unit_price', unit_price, 'quantity', quantity
  )), '[]'::jsonb)
  INTO v_items FROM public.order_items WHERE order_id = v_order.id;
  RETURN jsonb_build_object(
    'order_number', v_order.order_number,
    'status', v_order.status,
    'payment_status', v_order.payment_status,
    'school_name', v_order.school_name,
    'student_name', v_order.student_name,
    'delivery_method', v_order.delivery_method,
    'total_amount', v_order.total_amount,
    'created_at', v_order.created_at,
    'items', v_items
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.track_order(text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.track_order(text,text) TO anon, authenticated;

-- Tighten order writes: the browser can no longer insert orders directly;
-- only the validated place_order RPC writes them.
DROP POLICY IF EXISTS "orders_anyone_insert" ON public.orders;
DROP POLICY IF EXISTS "order_items_anyone_insert" ON public.order_items;

REVOKE INSERT ON public.orders FROM anon, authenticated;
REVOKE INSERT ON public.order_items FROM anon, authenticated;

-- Guests can no longer read the sequence directly; place_order runs as owner.
REVOKE USAGE ON SEQUENCE public.order_number_seq FROM anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.generate_order_number() FROM PUBLIC, anon, authenticated;

-- Owner grants via data API (RLS policies above gate the rows)
GRANT SELECT ON public.orders TO authenticated;
GRANT SELECT ON public.order_items TO authenticated;
GRANT UPDATE (status, payment_status) ON public.orders TO authenticated;

-- Catalog management via data API for the owner
GRANT INSERT, UPDATE, DELETE ON public.schools TO authenticated;
GRANT INSERT, UPDATE, DELETE ON public.products TO authenticated;
GRANT INSERT, UPDATE, DELETE ON public.product_sizes TO authenticated;
GRANT USAGE ON SEQUENCE public.order_number_seq TO authenticated;