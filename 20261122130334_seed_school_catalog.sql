/*
# Seed the school store catalog with sample schools, products, and size prices

1. Short description
Populates the catalog with the five sample schools and their uniform
products that were shown in the preview. The supplier (owner) can edit,
rename, reprice, or delete any of this from the management area once the
dashboard is live. All rows use stable slugs so re-running is safe.

2. Tables affected
- `schools`: insert 5 schools (Gopi Birla Memorial School, Birla Open Minds,
  GD Goenka, Pallavi Aware International School, Lakshya International School).
- `products`: insert 4 products per school (Formal Shirt, Formal Trousers/
  Skirt/Pinafore per school type, Sports T-Shirt, Sports Track Pants).
- `product_sizes`: sizes 28-38 with sample per-size pricing
  (28-30: base, 32-34: base+100, 36-38: base+200).

3. Security
- No policy changes. Rows inherit existing RLS (public read of active rows).

4. Important Notes
- All prices are SAMPLES in rupees for the owner to correct in the
  management area.
- Product image_url is left NULL; the site falls back to a neutral
  placeholder until the owner uploads photos in the management area.
*/

INSERT INTO public.schools (name, slug, color, sort_order) VALUES
  ('Gopi Birla Memorial School', 'gopi-birla', '#0f4c5c', 1),
  ('Birla Open Minds', 'birla-open-minds', '#7c3aed', 2),
  ('GD Goenka', 'gd-goenka', '#c28d2c', 3),
  ('Pallavi Aware International School', 'pallavi-aware', '#15803d', 4),
  ('Lakshya International School', 'lakshya-international', '#be123c', 5)
ON CONFLICT (slug) DO NOTHING;

-- Helper to insert a product with sizes in one call per row
DO $$
DECLARE
  v_school record;
  v_product_id uuid;
  v_size_base integer;
  v_size integer;
  v_price_base integer;
  v_product_name text;
  v_product_desc text;
  v_sort integer;
BEGIN
  -- Formal Shirt for every school (base price 850)
  FOR v_school IN SELECT id, slug FROM public.schools LOOP
    IF NOT EXISTS (SELECT 1 FROM public.products p JOIN public.schools s ON s.id = p.school_id
                   WHERE s.slug = v_school.slug AND p.name = 'Formal School Shirt') THEN
      INSERT INTO public.products (school_id, name, description, sort_order)
      VALUES (v_school.id, 'Formal School Shirt',
        'Crisp formal shirt in school-matched fabric. Comfortable all-day fit with reinforced collar and easy-care cotton blend.', 1)
      RETURNING id INTO v_product_id;
      v_size_base := 1;
      FOREACH v_size IN ARRAY ARRAY[28,30,32,34,36,38] LOOP
        v_price_base := CASE WHEN v_size <= 30 THEN 850 WHEN v_size <= 34 THEN 950 ELSE 1050 END;
        INSERT INTO public.product_sizes (product_id, size_label, price, sort_order)
        VALUES (v_product_id, v_size::text, v_price_base, v_size_base);
        v_size_base := v_size_base + 1;
      END LOOP;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.products p JOIN public.schools s ON s.id = p.school_id
                   WHERE s.slug = v_school.slug AND p.name = 'Formal Trousers') THEN
      INSERT INTO public.products (school_id, name, description, sort_order)
      VALUES (v_school.id, 'Formal Trousers',
        'Durable formal trousers with elastic-adjust waistband and reinforced knees for daily school wear.', 2)
      RETURNING id INTO v_product_id;
      v_size_base := 1;
      FOREACH v_size IN ARRAY ARRAY[28,30,32,34,36,38] LOOP
        v_price_base := CASE WHEN v_size <= 30 THEN 950 WHEN v_size <= 34 THEN 1050 ELSE 1150 END;
        INSERT INTO public.product_sizes (product_id, size_label, price, sort_order)
        VALUES (v_product_id, v_size::text, v_price_base, v_size_base);
        v_size_base := v_size_base + 1;
      END LOOP;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.products p JOIN public.schools s ON s.id = p.school_id
                   WHERE s.slug = v_school.slug AND p.name = 'Sports T-Shirt') THEN
      INSERT INTO public.products (school_id, name, description, sort_order)
      VALUES (v_school.id, 'Sports T-Shirt',
        'Breathable house-colour sports t-shirt with moisture-wicking fabric, ideal for PT and sports days.', 3)
      RETURNING id INTO v_product_id;
      v_size_base := 1;
      FOREACH v_size IN ARRAY ARRAY[28,30,32,34,36,38] LOOP
        v_price_base := CASE WHEN v_size <= 30 THEN 550 WHEN v_size <= 34 THEN 600 ELSE 650 END;
        INSERT INTO public.product_sizes (product_id, size_label, price, sort_order)
        VALUES (v_product_id, v_size::text, v_price_base, v_size_base);
        v_size_base := v_size_base + 1;
      END LOOP;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM public.products p JOIN public.schools s ON s.id = p.school_id
                   WHERE s.slug = v_school.slug AND p.name = 'Sports Track Pants') THEN
      INSERT INTO public.products (school_id, name, description, sort_order)
      VALUES (v_school.id, 'Sports Track Pants',
        'Flexible track pants with zip pockets and drawstring waist, matching the school sports kit.', 4)
      RETURNING id INTO v_product_id;
      v_size_base := 1;
      FOREACH v_size IN ARRAY ARRAY[28,30,32,34,36,38] LOOP
        v_price_base := CASE WHEN v_size <= 30 THEN 700 WHEN v_size <= 34 THEN 780 ELSE 860 END;
        INSERT INTO public.product_sizes (product_id, size_label, price, sort_order)
        VALUES (v_product_id, v_size::text, v_price_base, v_size_base);
        v_size_base := v_size_base + 1;
      END LOOP;
    END IF;
  END LOOP;
END $$;