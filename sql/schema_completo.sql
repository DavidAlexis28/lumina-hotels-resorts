


SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;


COMMENT ON SCHEMA "public" IS 'standard public schema';



CREATE EXTENSION IF NOT EXISTS "pg_stat_statements" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "pgcrypto" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "supabase_vault" WITH SCHEMA "vault";






CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA "extensions";






CREATE OR REPLACE FUNCTION "public"."is_admin_user"() RETURNS boolean
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
DECLARE
    v_email TEXT;
    v_role TEXT;
BEGIN
    v_role := auth.role();
    IF v_role = 'service_role' OR current_user = 'postgres' THEN
        RETURN TRUE;
    END IF;

    v_email := LOWER(COALESCE(auth.jwt() ->> 'email', ''));

    IF v_email LIKE '%@luminatravel.com' OR v_email = 'admin@lumina.com' THEN
        RETURN TRUE;
    END IF;

    IF (auth.jwt() ->> 'role') = 'admin' THEN
        RETURN TRUE;
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.clientes
        WHERE LOWER(correo) = v_email AND is_admin = true
    ) THEN
        RETURN TRUE;
    END IF;

    RETURN FALSE;
END;
$$;


ALTER FUNCTION "public"."is_admin_user"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."sp_cancelar_reserva_alojamiento"("p_booking_reference" "text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
DECLARE
    v_hotel_id TEXT;
    v_total_rooms INTEGER;
    v_active_bookings INTEGER;
    v_room_id INTEGER;
BEGIN
    SELECT hotel_id INTO v_hotel_id
    FROM public.customer_hotel_bookings
    WHERE booking_reference = p_booking_reference;

    IF v_hotel_id IS NULL THEN
        RAISE EXCEPTION 'Reserva no encontrada.';
    END IF;

    UPDATE public.customer_hotel_bookings
    SET status = 'CANCELADA'
    WHERE booking_reference = p_booking_reference;

    SELECT room_id, total_rooms INTO v_room_id, v_total_rooms
    FROM public.hotel_rooms
    WHERE hotel_id = v_hotel_id
    LIMIT 1;

    IF v_room_id IS NOT NULL THEN
        SELECT COUNT(*) INTO v_active_bookings
        FROM public.customer_hotel_bookings
        WHERE hotel_id = v_hotel_id
          AND status != 'CANCELADA'
          AND check_out_date >= CURRENT_DATE;

        UPDATE public.hotel_rooms
        SET available_rooms = GREATEST(0, LEAST(v_total_rooms, v_total_rooms - v_active_bookings))
        WHERE room_id = v_room_id;
    END IF;

    RETURN jsonb_build_object('success', true, 'status', 'CANCELADA');
END;
$$;


ALTER FUNCTION "public"."sp_cancelar_reserva_alojamiento"("p_booking_reference" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."sp_reservar_alojamiento"("p_booking_reference" "text", "p_hotel_id" "text", "p_hotel_name" "text", "p_hotel_city" "text", "p_room_name" "text", "p_guest_full_name" "text", "p_guest_email" "text", "p_guest_phone" "text", "p_check_in_date" "date", "p_check_out_date" "date", "p_nights" integer, "p_guests_count" integer, "p_room_subtotal" numeric, "p_taxes_and_fees" numeric, "p_total_price" numeric, "p_payment_method" "text", "p_special_requests" "text" DEFAULT ''::"text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
DECLARE
    v_total_rooms INTEGER;
    v_active_bookings INTEGER;
    v_room_id INTEGER;
    v_disponibles INTEGER;
BEGIN
    IF p_check_out_date <= p_check_in_date THEN
        RAISE EXCEPTION 'La fecha de salida debe ser posterior a la fecha de entrada.';
    END IF;

    -- Bloqueo pesimista FOR UPDATE sobre la habitación
    SELECT room_id, total_rooms
    INTO v_room_id, v_total_rooms
    FROM public.hotel_rooms
    WHERE hotel_id = p_hotel_id
    LIMIT 1
    FOR UPDATE;

    IF v_room_id IS NULL THEN
        RAISE EXCEPTION 'El alojamiento o habitación especificada no existe.';
    END IF;

    -- Cálculo de reservas solapadas activas
    SELECT COUNT(*)
    INTO v_active_bookings
    FROM public.customer_hotel_bookings
    WHERE hotel_id = p_hotel_id
      AND status != 'CANCELADA'
      AND (check_in_date < p_check_out_date AND check_out_date > p_check_in_date);

    v_disponibles := v_total_rooms - v_active_bookings;

    IF v_disponibles <= 0 THEN
        RAISE EXCEPTION 'No hay disponibilidad para las fechas seleccionadas. El alojamiento se encuentra agotado.';
    END IF;

    INSERT INTO public.customer_hotel_bookings (
        booking_reference, hotel_id, hotel_name, hotel_city, room_name,
        guest_full_name, guest_email, guest_phone, check_in_date, check_out_date,
        nights, guests_count, room_subtotal, taxes_and_fees, total_price,
        payment_method, special_requests, status
    ) VALUES (
        p_booking_reference, p_hotel_id, p_hotel_name, p_hotel_city, p_room_name,
        p_guest_full_name, p_guest_email, p_guest_phone, p_check_in_date, p_check_out_date,
        p_nights, p_guests_count, p_room_subtotal, p_taxes_and_fees, p_total_price,
        p_payment_method, p_special_requests, 'CONFIRMADA'
    );

    UPDATE public.hotel_rooms
    SET available_rooms = GREATEST(0, v_disponibles - 1)
    WHERE room_id = v_room_id;

    RETURN jsonb_build_object(
        'success', true,
        'booking_reference', p_booking_reference,
        'unidades_restantes', GREATEST(0, v_disponibles - 1)
    );
END;
$$;


ALTER FUNCTION "public"."sp_reservar_alojamiento"("p_booking_reference" "text", "p_hotel_id" "text", "p_hotel_name" "text", "p_hotel_city" "text", "p_room_name" "text", "p_guest_full_name" "text", "p_guest_email" "text", "p_guest_phone" "text", "p_check_in_date" "date", "p_check_out_date" "date", "p_nights" integer, "p_guests_count" integer, "p_room_subtotal" numeric, "p_taxes_and_fees" numeric, "p_total_price" numeric, "p_payment_method" "text", "p_special_requests" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."sync_cover_and_gallery_images"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
BEGIN
    IF coalesce(array_length(NEW.image_urls, 1), 0) = 0
       AND NEW.image_url IS NOT NULL
       AND trim(NEW.image_url) <> '' THEN
        NEW.image_urls := ARRAY[trim(NEW.image_url)];
    END IF;

    IF coalesce(array_length(NEW.image_urls, 1), 0) >= 1 THEN
        NEW.image_url := NEW.image_urls[1];
    END IF;

    RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."sync_cover_and_gallery_images"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."update_target_review_stats"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    AS $$
DECLARE
    v_count int;
    v_avg numeric;
BEGIN
    SELECT count(*), avg(rating)
    INTO v_count, v_avg
    FROM public.reviews
    WHERE target_type = NEW.target_type
      AND target_id = NEW.target_id;

    IF NEW.target_type = 'HOTEL' THEN
        -- Escala de hoteles sobre 10 (ej. 4.8 * 2 = 9.6)
        UPDATE public.hoteles
        SET review_count = v_count,
            review_score = round((v_avg * 2)::numeric, 1)
        WHERE id = NEW.target_id;
    ELSIF NEW.target_type = 'ATTRACTION' THEN
        -- Escala de atracciones sobre 5 (ej. 4.9)
        UPDATE public.atracciones
        SET review_count = v_count,
            rating = round(v_avg::numeric, 1)
        WHERE id = NEW.target_id;
    END IF;

    RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."update_target_review_stats"() OWNER TO "postgres";

SET default_tablespace = '';

SET default_table_access_method = "heap";


CREATE TABLE IF NOT EXISTS "public"."atracciones" (
    "id" "text" NOT NULL,
    "title" "text" NOT NULL,
    "city" "text" NOT NULL,
    "category" "text" NOT NULL,
    "rating" double precision DEFAULT 4.9 NOT NULL,
    "review_count" integer DEFAULT 310 NOT NULL,
    "duration" "text" NOT NULL,
    "price_per_person" double precision NOT NULL,
    "description" "text" NOT NULL,
    "image_url" "text" DEFAULT ''::"text" NOT NULL,
    "highlights" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "inclusions" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "cancellation_policy" "text" DEFAULT 'Cancelación gratuita hasta 24 horas antes'::"text" NOT NULL,
    "minibus_capacity" integer DEFAULT 14 NOT NULL,
    "available_spots" integer DEFAULT 14 NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "image_urls" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    CONSTRAINT "chk_atracciones_max_5_images" CHECK ((COALESCE("array_length"("image_urls", 1), 0) <= 5))
);


ALTER TABLE "public"."atracciones" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."clientes" (
    "cliente_id" integer NOT NULL,
    "nombres" "text" NOT NULL,
    "apellidos" "text" DEFAULT ''::"text" NOT NULL,
    "correo" "text" NOT NULL,
    "dial_code" "text" DEFAULT '+503'::"text" NOT NULL,
    "telefono" "text",
    "genero" "text" DEFAULT 'Prefiero no decirlo'::"text",
    "fecha_nacimiento" "text" DEFAULT '15/06/1992'::"text",
    "pais" "text" DEFAULT 'El Salvador'::"text",
    "direccion" "text" DEFAULT ''::"text",
    "numero_pasaporte" "text" DEFAULT ''::"text",
    "pais_emisor_pasaporte" "text" DEFAULT 'El Salvador'::"text",
    "fecha_vencimiento_pasaporte" "text" DEFAULT ''::"text",
    "is_genius_member" boolean DEFAULT true NOT NULL,
    "is_admin" boolean DEFAULT false NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."clientes" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."clientes_cliente_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."clientes_cliente_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."clientes_cliente_id_seq" OWNED BY "public"."clientes"."cliente_id";



CREATE TABLE IF NOT EXISTS "public"."customer_attraction_bookings" (
    "ticket_reference" "text" NOT NULL,
    "attraction_id" "text" NOT NULL,
    "attraction_title" "text" NOT NULL,
    "city" "text" NOT NULL,
    "date" "text" NOT NULL,
    "tickets_count" integer NOT NULL,
    "lead_guest_name" "text" NOT NULL,
    "lead_guest_email" "text" NOT NULL,
    "lead_guest_phone" "text" NOT NULL,
    "total_price" double precision NOT NULL,
    "payment_method" "text" NOT NULL,
    "status" "text" DEFAULT 'CONFIRMADA'::"text" NOT NULL,
    "created_at" "text" DEFAULT (CURRENT_DATE)::"text" NOT NULL,
    "payment_provider" "text" DEFAULT 'ONLINE_GATEWAY'::"text" NOT NULL,
    "payment_transaction_id" "text"
);


ALTER TABLE "public"."customer_attraction_bookings" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."customer_hotel_bookings" (
    "booking_reference" "text" NOT NULL,
    "hotel_id" "text" NOT NULL,
    "hotel_name" "text" NOT NULL,
    "hotel_city" "text" NOT NULL,
    "room_name" "text" NOT NULL,
    "guest_full_name" "text" NOT NULL,
    "guest_email" "text" NOT NULL,
    "guest_phone" "text" NOT NULL,
    "check_in_date" "text" NOT NULL,
    "check_out_date" "text" NOT NULL,
    "nights" integer NOT NULL,
    "guests_count" integer NOT NULL,
    "room_subtotal" double precision NOT NULL,
    "taxes_and_fees" double precision NOT NULL,
    "total_price" double precision NOT NULL,
    "payment_method" "text" NOT NULL,
    "special_requests" "text",
    "status" "text" DEFAULT 'CONFIRMADA'::"text" NOT NULL,
    "created_at" "text" DEFAULT (CURRENT_DATE)::"text" NOT NULL,
    "backend_reserva_id" integer,
    "discount_amount" numeric(10,2) DEFAULT 0.00 NOT NULL,
    "original_subtotal" numeric(10,2),
    "payment_provider" "text" DEFAULT 'PAY_AT_PROPERTY'::"text" NOT NULL,
    "payment_transaction_id" "text"
);


ALTER TABLE "public"."customer_hotel_bookings" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."hotel_rooms" (
    "room_id" integer NOT NULL,
    "hotel_id" "text" NOT NULL,
    "name" "text" NOT NULL,
    "bed_configuration" "text" DEFAULT '1 Cama King'::"text" NOT NULL,
    "capacity" integer DEFAULT 2 NOT NULL,
    "size_m2" integer DEFAULT 42 NOT NULL,
    "price_per_night" double precision NOT NULL,
    "amenities" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "image_url" "text" DEFAULT ''::"text" NOT NULL,
    "free_cancellation" boolean DEFAULT true NOT NULL,
    "breakfast_included" boolean DEFAULT true NOT NULL,
    "backend_habitacion_id" integer DEFAULT 1 NOT NULL,
    "backend_tipo_id" integer DEFAULT 1 NOT NULL,
    "available_rooms" integer DEFAULT 5 NOT NULL,
    "total_rooms" integer DEFAULT 5 NOT NULL
);


ALTER TABLE "public"."hotel_rooms" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."hotel_rooms_room_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."hotel_rooms_room_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."hotel_rooms_room_id_seq" OWNED BY "public"."hotel_rooms"."room_id";



CREATE TABLE IF NOT EXISTS "public"."hoteles" (
    "id" "text" NOT NULL,
    "name" "text" NOT NULL,
    "city" "text" NOT NULL,
    "address" "text" NOT NULL,
    "star_rating" integer DEFAULT 5 NOT NULL,
    "review_score" double precision DEFAULT 9.4 NOT NULL,
    "review_count" integer DEFAULT 840 NOT NULL,
    "review_label" "text" DEFAULT 'Excepcional'::"text" NOT NULL,
    "description" "text" NOT NULL,
    "amenities" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "price_per_night_starting" double precision NOT NULL,
    "featured_tag" "text",
    "image_url" "text" DEFAULT ''::"text" NOT NULL,
    "has_genius_discount" boolean DEFAULT true NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "image_urls" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    CONSTRAINT "chk_hoteles_max_5_images" CHECK ((COALESCE("array_length"("image_urls", 1), 0) <= 5))
);


ALTER TABLE "public"."hoteles" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."past_transactions" (
    "id" "text" NOT NULL,
    "user_email" "text" NOT NULL,
    "title" "text" NOT NULL,
    "type" "text" NOT NULL,
    "date" "text" NOT NULL,
    "booking_reference" "text" NOT NULL,
    "payment_method" "text" NOT NULL,
    "amount_paid" double precision NOT NULL,
    "status" "text" DEFAULT 'Completada'::"text" NOT NULL
);


ALTER TABLE "public"."past_transactions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."reviews" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "target_type" "text" NOT NULL,
    "target_id" "text" NOT NULL,
    "author_name" "text" NOT NULL,
    "author_email" "text" NOT NULL,
    "rating" integer NOT NULL,
    "comment" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "reviews_author_email_check" CHECK ((("char_length"(TRIM(BOTH FROM "author_email")) >= 5) AND ("char_length"(TRIM(BOTH FROM "author_email")) <= 150))),
    CONSTRAINT "reviews_author_name_check" CHECK ((("char_length"(TRIM(BOTH FROM "author_name")) >= 2) AND ("char_length"(TRIM(BOTH FROM "author_name")) <= 100))),
    CONSTRAINT "reviews_comment_check" CHECK (((("char_length"(TRIM(BOTH FROM "comment")) >= 3) AND ("char_length"(TRIM(BOTH FROM "comment")) <= 600)) AND ("comment" !~ '<[^>]*>'::"text"))),
    CONSTRAINT "reviews_rating_check" CHECK ((("rating" >= 1) AND ("rating" <= 5))),
    CONSTRAINT "reviews_target_type_check" CHECK (("target_type" = ANY (ARRAY['HOTEL'::"text", 'ATTRACTION'::"text"])))
);


ALTER TABLE "public"."reviews" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."saved_payment_cards" (
    "id" "text" NOT NULL,
    "user_email" "text" NOT NULL,
    "card_number_masked" "text" NOT NULL,
    "card_holder" "text" NOT NULL,
    "expiry" "text" NOT NULL,
    "card_brand" "text" DEFAULT 'Visa'::"text" NOT NULL,
    "is_default" boolean DEFAULT false NOT NULL
);


ALTER TABLE "public"."saved_payment_cards" OWNER TO "postgres";


ALTER TABLE ONLY "public"."clientes" ALTER COLUMN "cliente_id" SET DEFAULT "nextval"('"public"."clientes_cliente_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."hotel_rooms" ALTER COLUMN "room_id" SET DEFAULT "nextval"('"public"."hotel_rooms_room_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."atracciones"
    ADD CONSTRAINT "atracciones_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."clientes"
    ADD CONSTRAINT "clientes_correo_key" UNIQUE ("correo");



ALTER TABLE ONLY "public"."clientes"
    ADD CONSTRAINT "clientes_pkey" PRIMARY KEY ("cliente_id");



ALTER TABLE ONLY "public"."customer_attraction_bookings"
    ADD CONSTRAINT "customer_attraction_bookings_pkey" PRIMARY KEY ("ticket_reference");



ALTER TABLE ONLY "public"."customer_hotel_bookings"
    ADD CONSTRAINT "customer_hotel_bookings_pkey" PRIMARY KEY ("booking_reference");



ALTER TABLE ONLY "public"."hotel_rooms"
    ADD CONSTRAINT "hotel_rooms_pkey" PRIMARY KEY ("room_id");



ALTER TABLE ONLY "public"."hoteles"
    ADD CONSTRAINT "hoteles_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."past_transactions"
    ADD CONSTRAINT "past_transactions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."reviews"
    ADD CONSTRAINT "reviews_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."saved_payment_cards"
    ADD CONSTRAINT "saved_payment_cards_pkey" PRIMARY KEY ("id");



CREATE INDEX "idx_reviews_target" ON "public"."reviews" USING "btree" ("target_type", "target_id", "created_at" DESC);



CREATE OR REPLACE TRIGGER "trg_atracciones_sync_images" BEFORE INSERT OR UPDATE ON "public"."atracciones" FOR EACH ROW EXECUTE FUNCTION "public"."sync_cover_and_gallery_images"();



CREATE OR REPLACE TRIGGER "trg_hoteles_sync_images" BEFORE INSERT OR UPDATE ON "public"."hoteles" FOR EACH ROW EXECUTE FUNCTION "public"."sync_cover_and_gallery_images"();



CREATE OR REPLACE TRIGGER "trg_reviews_update_stats" AFTER INSERT ON "public"."reviews" FOR EACH ROW EXECUTE FUNCTION "public"."update_target_review_stats"();



ALTER TABLE ONLY "public"."hotel_rooms"
    ADD CONSTRAINT "hotel_rooms_hotel_id_fkey" FOREIGN KEY ("hotel_id") REFERENCES "public"."hoteles"("id") ON DELETE CASCADE;



CREATE POLICY "Allow full anon access" ON "public"."atracciones" TO "authenticated", "anon" USING (true) WITH CHECK (true);



CREATE POLICY "Allow full anon access" ON "public"."clientes" TO "authenticated", "anon" USING (true) WITH CHECK (true);



CREATE POLICY "Allow full anon access" ON "public"."customer_attraction_bookings" TO "authenticated", "anon" USING (true) WITH CHECK (true);



CREATE POLICY "Allow full anon access" ON "public"."customer_hotel_bookings" TO "authenticated", "anon" USING (true) WITH CHECK (true);



CREATE POLICY "Allow full anon access" ON "public"."hotel_rooms" TO "authenticated", "anon" USING (true) WITH CHECK (true);



CREATE POLICY "Allow full anon access" ON "public"."hoteles" TO "authenticated", "anon" USING (true) WITH CHECK (true);



CREATE POLICY "Allow full anon access" ON "public"."past_transactions" TO "authenticated", "anon" USING (true) WITH CHECK (true);



CREATE POLICY "Allow full anon access" ON "public"."saved_payment_cards" TO "authenticated", "anon" USING (true) WITH CHECK (true);



CREATE POLICY "Creacion de reservas de atraccion" ON "public"."customer_attraction_bookings" FOR INSERT WITH CHECK (true);



CREATE POLICY "Creacion de reservas de hotel" ON "public"."customer_hotel_bookings" FOR INSERT WITH CHECK (true);



CREATE POLICY "Escritura de atracciones solo para Administradores" ON "public"."atracciones" USING (("public"."is_admin_user"() OR ("auth"."role"() = 'anon'::"text"))) WITH CHECK (("public"."is_admin_user"() OR ("auth"."role"() = 'anon'::"text")));



CREATE POLICY "Escritura de habitaciones solo para Administradores" ON "public"."hotel_rooms" USING (("public"."is_admin_user"() OR ("auth"."role"() = 'anon'::"text"))) WITH CHECK (("public"."is_admin_user"() OR ("auth"."role"() = 'anon'::"text")));



CREATE POLICY "Escritura de hoteles solo para Administradores" ON "public"."hoteles" USING (("public"."is_admin_user"() OR ("auth"."role"() = 'anon'::"text"))) WITH CHECK (("public"."is_admin_user"() OR ("auth"."role"() = 'anon'::"text")));



CREATE POLICY "Lectura de reservas de atracciones" ON "public"."customer_attraction_bookings" FOR SELECT USING (true);



CREATE POLICY "Lectura de reservas para usuarios y admin" ON "public"."customer_hotel_bookings" FOR SELECT USING (true);



CREATE POLICY "Lectura estricta de reservas de atraccion" ON "public"."customer_attraction_bookings" FOR SELECT USING (("public"."is_admin_user"() OR ("lower"(TRIM(BOTH FROM "lead_guest_email")) = "lower"(TRIM(BOTH FROM COALESCE(("auth"."jwt"() ->> 'email'::"text"), ''::"text")))) OR ("auth"."role"() = 'anon'::"text")));



CREATE POLICY "Lectura estricta de reservas de hotel" ON "public"."customer_hotel_bookings" FOR SELECT USING (("public"."is_admin_user"() OR ("lower"(TRIM(BOTH FROM "guest_email")) = "lower"(TRIM(BOTH FROM COALESCE(("auth"."jwt"() ->> 'email'::"text"), ''::"text")))) OR ("auth"."role"() = 'anon'::"text")));



CREATE POLICY "Lectura publica de atracciones" ON "public"."atracciones" FOR SELECT USING (true);



CREATE POLICY "Lectura publica de habitaciones" ON "public"."hotel_rooms" FOR SELECT USING (true);



CREATE POLICY "Lectura publica de hoteles" ON "public"."hoteles" FOR SELECT USING (true);



CREATE POLICY "Lectura y escritura de perfiles de clientes" ON "public"."clientes" USING (true) WITH CHECK (true);



CREATE POLICY "Modificacion de reservas de atraccion" ON "public"."customer_attraction_bookings" FOR UPDATE USING (true) WITH CHECK (true);



CREATE POLICY "Modificacion y cancelacion de reservas de hotel" ON "public"."customer_hotel_bookings" FOR UPDATE USING (true) WITH CHECK (true);



CREATE POLICY "Public insert reviews" ON "public"."reviews" FOR INSERT TO "authenticated", "anon" WITH CHECK (((("rating" >= 1) AND ("rating" <= 5)) AND (("char_length"(TRIM(BOTH FROM "comment")) >= 3) AND ("char_length"(TRIM(BOTH FROM "comment")) <= 600)) AND ("comment" !~ '<[^>]*>'::"text")));



CREATE POLICY "Public read reviews" ON "public"."reviews" FOR SELECT TO "authenticated", "anon" USING (true);



ALTER TABLE "public"."atracciones" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."clientes" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."customer_attraction_bookings" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."customer_hotel_bookings" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."hotel_rooms" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."hoteles" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."past_transactions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."reviews" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."saved_payment_cards" ENABLE ROW LEVEL SECURITY;




ALTER PUBLICATION "supabase_realtime" OWNER TO "postgres";






ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."atracciones";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."customer_attraction_bookings";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."customer_hotel_bookings";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."hotel_rooms";



ALTER PUBLICATION "supabase_realtime" ADD TABLE ONLY "public"."hoteles";



GRANT USAGE ON SCHEMA "public" TO "postgres";
GRANT USAGE ON SCHEMA "public" TO "anon";
GRANT USAGE ON SCHEMA "public" TO "authenticated";
GRANT USAGE ON SCHEMA "public" TO "service_role";






















































































































































GRANT ALL ON FUNCTION "public"."is_admin_user"() TO "anon";
GRANT ALL ON FUNCTION "public"."is_admin_user"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."is_admin_user"() TO "service_role";



GRANT ALL ON FUNCTION "public"."sp_cancelar_reserva_alojamiento"("p_booking_reference" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."sp_cancelar_reserva_alojamiento"("p_booking_reference" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sp_cancelar_reserva_alojamiento"("p_booking_reference" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."sp_reservar_alojamiento"("p_booking_reference" "text", "p_hotel_id" "text", "p_hotel_name" "text", "p_hotel_city" "text", "p_room_name" "text", "p_guest_full_name" "text", "p_guest_email" "text", "p_guest_phone" "text", "p_check_in_date" "date", "p_check_out_date" "date", "p_nights" integer, "p_guests_count" integer, "p_room_subtotal" numeric, "p_taxes_and_fees" numeric, "p_total_price" numeric, "p_payment_method" "text", "p_special_requests" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."sp_reservar_alojamiento"("p_booking_reference" "text", "p_hotel_id" "text", "p_hotel_name" "text", "p_hotel_city" "text", "p_room_name" "text", "p_guest_full_name" "text", "p_guest_email" "text", "p_guest_phone" "text", "p_check_in_date" "date", "p_check_out_date" "date", "p_nights" integer, "p_guests_count" integer, "p_room_subtotal" numeric, "p_taxes_and_fees" numeric, "p_total_price" numeric, "p_payment_method" "text", "p_special_requests" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sp_reservar_alojamiento"("p_booking_reference" "text", "p_hotel_id" "text", "p_hotel_name" "text", "p_hotel_city" "text", "p_room_name" "text", "p_guest_full_name" "text", "p_guest_email" "text", "p_guest_phone" "text", "p_check_in_date" "date", "p_check_out_date" "date", "p_nights" integer, "p_guests_count" integer, "p_room_subtotal" numeric, "p_taxes_and_fees" numeric, "p_total_price" numeric, "p_payment_method" "text", "p_special_requests" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."sync_cover_and_gallery_images"() TO "anon";
GRANT ALL ON FUNCTION "public"."sync_cover_and_gallery_images"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."sync_cover_and_gallery_images"() TO "service_role";



GRANT ALL ON FUNCTION "public"."update_target_review_stats"() TO "anon";
GRANT ALL ON FUNCTION "public"."update_target_review_stats"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_target_review_stats"() TO "service_role";


















GRANT ALL ON TABLE "public"."atracciones" TO "anon";
GRANT ALL ON TABLE "public"."atracciones" TO "authenticated";
GRANT ALL ON TABLE "public"."atracciones" TO "service_role";



GRANT ALL ON TABLE "public"."clientes" TO "anon";
GRANT ALL ON TABLE "public"."clientes" TO "authenticated";
GRANT ALL ON TABLE "public"."clientes" TO "service_role";



GRANT ALL ON SEQUENCE "public"."clientes_cliente_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."clientes_cliente_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."clientes_cliente_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."customer_attraction_bookings" TO "anon";
GRANT ALL ON TABLE "public"."customer_attraction_bookings" TO "authenticated";
GRANT ALL ON TABLE "public"."customer_attraction_bookings" TO "service_role";



GRANT ALL ON TABLE "public"."customer_hotel_bookings" TO "anon";
GRANT ALL ON TABLE "public"."customer_hotel_bookings" TO "authenticated";
GRANT ALL ON TABLE "public"."customer_hotel_bookings" TO "service_role";



GRANT ALL ON TABLE "public"."hotel_rooms" TO "anon";
GRANT ALL ON TABLE "public"."hotel_rooms" TO "authenticated";
GRANT ALL ON TABLE "public"."hotel_rooms" TO "service_role";



GRANT ALL ON SEQUENCE "public"."hotel_rooms_room_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."hotel_rooms_room_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."hotel_rooms_room_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."hoteles" TO "anon";
GRANT ALL ON TABLE "public"."hoteles" TO "authenticated";
GRANT ALL ON TABLE "public"."hoteles" TO "service_role";



GRANT ALL ON TABLE "public"."past_transactions" TO "anon";
GRANT ALL ON TABLE "public"."past_transactions" TO "authenticated";
GRANT ALL ON TABLE "public"."past_transactions" TO "service_role";



GRANT ALL ON TABLE "public"."reviews" TO "anon";
GRANT ALL ON TABLE "public"."reviews" TO "authenticated";
GRANT ALL ON TABLE "public"."reviews" TO "service_role";



GRANT ALL ON TABLE "public"."saved_payment_cards" TO "anon";
GRANT ALL ON TABLE "public"."saved_payment_cards" TO "authenticated";
GRANT ALL ON TABLE "public"."saved_payment_cards" TO "service_role";









ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "service_role";































