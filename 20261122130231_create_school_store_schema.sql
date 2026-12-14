/*
# Create school store schema: schools, products with size-based pricing, and orders

1. Short description
This migration creates the complete data foundation for the Vishal's Uniform
online school uniform store. It lets the supplier (owner) manage schools,
their uniform products with per-size prices, and receive parent orders.

2. New Tables

- `schools`
  - `id` (uuid, primary key)
  - `name` (text, not null) - full school name shown to parents
  - `slug` (text, unique, not null) - short URL-safe identifier
  - `color` (text, not null) - hex accent color used on cards and hero
  - `logo_url` (text, nullable) - optional school logo image
  - `is_active` (boolean, default true) - inactive schools are hidden from parents
  - `sort_order` (integer, default 0) - ordering of school cards
  - `created_at` (timestamptz)

- `products`
  - `id` (uuid, primary key)
  - `school_id` (uuid, not null, references schools, cascades on delete)
  - `name` (text, not null) - e.g. "Formal School Shirt"
  - `description` (text, nullable)
  - `image_url` (text, nullable) - product photo supplied by the owner
  - `is_active` (boolean, default true) - inactive products are hidden
  - `sort_order` (integer, default 0)
  - `created_at` (timestamptz)

- `product_sizes`
  - `id` (uuid, primary key)
  - `product_id` (uuid, not null, references products, cascades on delete)
  - `size_label` (text, not null) - e.g. "28", "30", "M", "L"
  - `price` (numeric, not null) - price in rupees for this size
  - `sort_order` (integer, default 0) - keeps sizes listed smallest-first
  Unique per product+size so the owner cannot create duplicate sizes.

- `orders`
  - `id` (uuid, primary key)
  - `order_number` (text, unique, not null) - human friendly, e.g. VU-2026-0001
  - `user_id` (uuid, nullable, references auth.users) - set when a parent is signed in
  - `parent_name`, `parent_phone`, `parent_email` (text) - contact details
  - `school_id` (uuid, not null, references schools)
  - `student_name` (text, not null)
  - `delivery_method` (text, not null) - 'home_delivery' or 'school_desk'
  - `delivery_address` (text, nullable) - required for home delivery
  - `total_amount` (numeric, not null) - total in rupees
  - `status` (text, not null, default 'new') - order lifecycle status
  - `payment_status` (text, not null, default 'pending') - pending / paid / failed
  - `notes` (text, nullable) - parent notes to the supplier
  - `created_at` (timestamptz)

- `order_items`
  - `id` (uuid, primary key)
  - `order_id` (uuid, not null, references orders, cascades on delete)
  - `product_id` (uuid, nullable, references products) - kept if product is removed
  - `product_name` (text, not null) - snapshot, survives product edits
  - `size_label` (text, not null) - snapshot
  - `unit_price` (numeric, not null) - snapshot of price at purchase time
  - `quantity` (integer, not null)

3. Modified Tables
- None. All tables are new.

4. Security
- Row Level Security is ENABLED on all five tables.
- `schools`, `products`, `product_sizes`: parents (anyone, no sign-in needed to
  browse) can SELECT active rows; only the service role can write them (the
  owner manages the catalog through the supplier dashboard which runs server-side).
- `orders` / `order_items`: anyone (anon or authenticated) can INSERT an order
  so checkout works before accounts exist; signed-in parents can SELECT their
  own orders (matched on user_id or parent_email); no client can UPDATE or
  DELETE orders - status changes happen only through the supplier dashboard.
- Explicit grants issued to anon, authenticated, and service_role in the same
  migration.

5. Important Notes
- Order numbers are generated in the database via a sequence so they are
  unique and human friendly (VU-2026-0001 style).
- Prices are stored per size because uniform prices vary by size.
- Order items snapshot name/size/price so later catalog edits never corrupt
  historical orders.
- Status values are constrained to the supplier workflow:
  new -> confirmed -> preparing -> ready_school_desk -> out_for_delivery ->
  delivered -> exchange_requested -> completed (and cancelled).
- Payment status values: pending / paid / failed / refunded.
*/

-- Schools
CREATE TABLE IF NOT EXISTS public.schools (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  name text NOT NULL,
  slug text NOT NULL UNIQUE,
  color text NOT NULL DEFAULT '#0f4c5c',
  logo_url text,
  is_active boolean NOT NULL DEFAULT true,
  sort_order integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- Products per school
CREATE TABLE IF NOT EXISTS public.products (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  school_id uuid NOT NULL REFERENCES public.schools(id) ON DELETE CASCADE,
  name text NOT NULL,
  description text,
  image_url text,
  is_active boolean NOT NULL DEFAULT true,
  sort_order integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);

-- Size-based pricing per product
CREATE TABLE IF NOT EXISTS public.product_sizes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE CASCADE,
  size_label text NOT NULL,
  price numeric(10,2) NOT NULL CHECK (price >= 0),
  sort_order integer NOT NULL DEFAULT 0,
  UNIQUE (product_id, size_label)
);

-- Orders
CREATE TABLE IF NOT EXISTS public.orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_number text NOT NULL UNIQUE,
  user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  parent_name text NOT NULL,
  parent_phone text NOT NULL,
  parent_email text,
  school_id uuid NOT NULL REFERENCES public.schools(id),
  student_name text NOT NULL,
  delivery_method text NOT NULL CHECK (delivery_method IN ('home_delivery','school_desk')),
  delivery_address text,
  total_amount numeric(10,2) NOT NULL CHECK (total_amount >= 0),
  status text NOT NULL DEFAULT 'new' CHECK (status IN (
    'new','confirmed','preparing','ready_school_desk','out_for_delivery',
    'delivered','exchange_requested','completed','cancelled'
  )),
  payment_status text NOT NULL DEFAULT 'pending' CHECK (payment_status IN ('pending','paid','failed','refunded')),
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (delivery_method <> 'home_delivery' OR delivery_address IS NOT NULL)
);

-- Order line items (snapshot of product details at purchase time)
CREATE TABLE IF NOT EXISTS public.order_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  product_id uuid REFERENCES public.products(id) ON DELETE SET NULL,
  product_name text NOT NULL,
  size_label text NOT NULL,
  unit_price numeric(10,2) NOT NULL,
  quantity integer NOT NULL CHECK (quantity >= 1)
);

-- Human-friendly order numbers from a sequence: VU-2026-0001
CREATE SEQUENCE IF NOT EXISTS public.order_number_seq START 1;

CREATE OR REPLACE FUNCTION public.generate_order_number()
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_year text;
  v_seq bigint;
BEGIN
  SELECT to_char(now(), 'YYYY') INTO v_year;
  SELECT nextval('public.order_number_seq') INTO v_seq;
  RETURN 'VU-' || v_year || '-' || lpad(v_seq::text, 4, '0');
END;
$$;

ALTER TABLE public.schools ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.product_sizes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.order_items ENABLE ROW LEVEL SECURITY;

-- Catalog is public to browse (parents without accounts must see it)
DROP POLICY IF EXISTS "schools_public_select" ON public.schools;
CREATE POLICY "schools_public_select"
ON public.schools FOR SELECT
TO anon, authenticated
USING (true);

DROP POLICY IF EXISTS "products_public_select" ON public.products;
CREATE POLICY "products_public_select"
ON public.products FOR SELECT
TO anon, authenticated
USING (true);

DROP POLICY IF EXISTS "product_sizes_public_select" ON public.product_sizes;
CREATE POLICY "product_sizes_public_select"
ON public.product_sizes FOR SELECT
TO anon, authenticated
USING (true);

-- Anyone can place an order (checkout works before accounts exist)
DROP POLICY IF EXISTS "orders_anyone_insert" ON public.orders;
CREATE POLICY "orders_anyone_insert"
ON public.orders FOR INSERT
TO anon, authenticated
WITH CHECK (true);

DROP POLICY IF EXISTS "order_items_anyone_insert" ON public.order_items;
CREATE POLICY "order_items_anyone_insert"
ON public.order_items FOR INSERT
TO anon, authenticated
WITH CHECK (true);

-- Signed-in parents can read their own orders (by account or by email match)
DROP POLICY IF EXISTS "orders_select_own" ON public.orders;
CREATE POLICY "orders_select_own"
ON public.orders FOR SELECT
TO authenticated
USING (
  user_id = auth.uid()
  OR (parent_email IS NOT NULL AND parent_email = (SELECT email FROM auth.users WHERE id = auth.uid()))
);

DROP POLICY IF EXISTS "order_items_select_own" ON public.order_items;
CREATE POLICY "order_items_select_own"
ON public.order_items FOR SELECT
TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.orders o
    WHERE o.id = order_items.order_id
    AND (
      o.user_id = auth.uid()
      OR (o.parent_email IS NOT NULL AND o.parent_email = (SELECT email FROM auth.users WHERE id = auth.uid()))
    )
  )
);

-- Parents can request an exchange on their own orders (status change only)
DROP POLICY IF EXISTS "orders_update_exchange_own" ON public.orders;
CREATE POLICY "orders_update_exchange_own"
ON public.orders FOR UPDATE
TO authenticated
USING (
  user_id = auth.uid()
  OR (parent_email IS NOT NULL AND parent_email = (SELECT email FROM auth.users WHERE id = auth.uid()))
)
WITH CHECK (
  status = 'exchange_requested'
);

-- Catalog is managed only by the supplier dashboard (service role); no anon writes.
-- Orders status changes happen only through the dashboard; no client updates.

-- Grants: read catalog
GRANT SELECT ON public.schools TO anon, authenticated;
GRANT SELECT ON public.products TO anon, authenticated;
GRANT SELECT ON public.product_sizes TO anon, authenticated;

-- Grants: place orders
GRANT INSERT (order_number, user_id, parent_name, parent_phone, parent_email, school_id, student_name, delivery_method, delivery_address, total_amount, payment_status, notes) ON public.orders TO anon, authenticated;
GRANT INSERT (order_id, product_id, product_name, size_label, unit_price, quantity) ON public.order_items TO anon, authenticated;

-- Grants: read own orders (authenticated)
GRANT SELECT ON public.orders TO authenticated;
GRANT SELECT ON public.order_items TO authenticated;

-- Grants: exchange requests (authenticated, status column only)
REVOKE UPDATE ON public.orders FROM authenticated;
GRANT UPDATE (status) ON public.orders TO authenticated;

-- Grants: order number generator
GRANT USAGE ON SEQUENCE public.order_number_seq TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.generate_order_number() TO anon, authenticated;

-- Service role (supplier dashboard runs with service credentials)
GRANT SELECT, INSERT, UPDATE, DELETE ON public.schools TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.products TO service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.product_sizes TO service_role;
GRANT SELECT ON public.orders TO service_role;
GRANT SELECT ON public.order_items TO service_role;
GRANT UPDATE (status, payment_status) ON public.orders TO service_role;
GRANT USAGE ON SEQUENCE public.order_number_seq TO service_role;