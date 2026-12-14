/*
# Fix place_order: store the real product id on each order item

1. Short description
The previous version of the `place_order` function wrote the product *size*
id into `order_items.product_id` instead of the product's own id, and its
row-by-row validation used a record variable that was hard to read. This
migration replaces the function with a corrected, clearer version using
scalar variables that capture product id, name, size label, price, and
availability separately.

2. Tables affected
- No table changes. Only the `place_order` function body is replaced.

3. Security
- Grants unchanged: executable by anon and authenticated, revoked from PUBLIC.
- The function still runs as the definer, validates every item against the
  live catalog, recomputes the total server-side, and writes the order plus
  items atomically.
*/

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
  v_size_id uuid;
  v_qty integer;
  v_product_id uuid;
  v_product_name text;
  v_size_label text;
  v_unit_price numeric;
  v_product_active boolean;
  v_school_active boolean;
  v_total numeric := 0;
BEGIN
  -- Required fields
  IF p_school_id IS NULL OR p_student_name IS NULL OR p_parent_name IS NULL
     OR p_parent_phone IS NULL THEN
    RAISE EXCEPTION 'Missing required order details';
  END IF;
  IF p_delivery_method NOT IN ('home_delivery','school_desk') THEN
    RAISE EXCEPTION 'Invalid delivery method';
  END IF;
  IF p_delivery_method = 'home_delivery'
     AND (p_delivery_address IS NULL OR btrim(p_delivery_address) = '') THEN
    RAISE EXCEPTION 'Delivery address required for home delivery';
  END IF;
  IF p_items IS NULL OR jsonb_array_length(p_items) = 0
     OR jsonb_array_length(p_items) > 50 THEN
    RAISE EXCEPTION 'Order must contain between 1 and 50 items';
  END IF;

  SELECT is_active INTO v_school_active FROM public.schools WHERE id = p_school_id;
  IF v_school_active IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'School not available';
  END IF;

  v_user_id := auth.uid();

  INSERT INTO public.orders (order_number, user_id, parent_name, parent_phone, parent_email,
    school_id, student_name, delivery_method, delivery_address, total_amount, payment_status, notes)
  VALUES (
    'TEMP-' || gen_random_uuid()::text,
    v_user_id, p_parent_name, p_parent_phone, p_parent_email,
    p_school_id, p_student_name, p_delivery_method, p_delivery_address,
    0, 'pending', p_notes
  )
  RETURNING id INTO v_order_id;

  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_size_id := (v_item->>'size_id')::uuid;
    v_qty := (v_item->>'quantity')::int;

    IF v_qty IS NULL OR v_qty < 1 OR v_qty > 20 THEN
      RAISE EXCEPTION 'Invalid quantity';
    END IF;

    SELECT ps.price, p.id, p.name, ps.size_label, p.is_active
    INTO v_unit_price, v_product_id, v_product_name, v_size_label, v_product_active
    FROM public.product_sizes ps
    JOIN public.products p ON p.id = ps.product_id
    WHERE ps.id = v_size_id;

    IF v_product_id IS NULL OR v_product_active IS DISTINCT FROM true THEN
      RAISE EXCEPTION 'A selected item is no longer available';
    END IF;

    v_total := v_total + (v_unit_price * v_qty);

    INSERT INTO public.order_items (order_id, product_id, product_name, size_label, unit_price, quantity)
    VALUES (v_order_id, v_product_id, v_product_name, v_size_label, v_unit_price, v_qty);
  END LOOP;

  UPDATE public.orders SET total_amount = v_total WHERE id = v_order_id;

  v_order_number := 'VU-' || to_char(now(),'YYYY') || '-' || lpad(nextval('public.order_number_seq')::text, 4, '0');
  UPDATE public.orders SET order_number = v_order_number WHERE id = v_order_id;

  RETURN v_order_number;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.place_order(uuid,text,text,text,text,text,text,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.place_order(uuid,text,text,text,text,text,text,text,jsonb) TO anon, authenticated;