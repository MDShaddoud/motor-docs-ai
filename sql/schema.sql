--
-- PostgreSQL database dump
--

\restrict dz7PrR30tUvWzYutKuhbuBtHpBSgbe4zmses4h6he7mgiJSZfcqLVn2Poptld0S

-- Dumped from database version 17.12
-- Dumped by pg_dump version 17.12 (Debian 17.12-1.pgdg13+1)

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: public; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA public;


--
-- Name: SCHEMA public; Type: COMMENT; Schema: -; Owner: -
--

COMMENT ON SCHEMA public IS 'standard public schema';


--
-- Name: case_summary(bigint); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.case_summary(p_case_id bigint) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare
  v_case_type text; v_required text[]; v_optional text[]; v_allow text[];
  v_received text[]; v_missing text[]; v_expired text[]; v_unclear text[];
  v_mismatch boolean; v_status text; v_last timestamptz;
begin
  select case_type into v_case_type from cases where id = p_case_id;
  select required_docs, optional_docs, coalesce(allow_expired,'{}')
    into v_required, v_optional, v_allow from rules where case_type = v_case_type;

  -- received / unclear: latest document of each type
  with latest as (
    select distinct on (doc_type) doc_type, needs_review
    from case_documents
    where case_id = p_case_id and doc_type = any(v_required || v_optional)
    order by doc_type, received_at desc)
  select coalesce(array_agg(doc_type) filter (where not needs_review), '{}'),
         coalesce(array_agg(doc_type) filter (where needs_review), '{}')
  into v_received, v_unclear from latest;

  -- expiry: latest document of each type THAT HAS A DATE (ignores back sides)
  with dated as (
    select distinct on (doc_type) doc_type, expiry_date
    from case_documents
    where case_id = p_case_id and doc_type = any(v_required || v_optional)
      and expiry_date is not null
    order by doc_type, received_at desc)
  select coalesce(array_agg(doc_type) filter (
           where expiry_date < current_date and not (doc_type = any(v_allow))), '{}')
  into v_expired from dated;

  -- names: same person if one name's words contain the other's
  with latest as (
    select distinct on (doc_type) doc_type, norm_name(name_on_doc) as nm
    from case_documents
    where case_id = p_case_id and doc_type = any(v_required || v_optional)
      and name_on_doc is not null
    order by doc_type, received_at desc)
  select exists (
    select 1 from latest a join latest b on a.doc_type < b.doc_type
    where cardinality(a.nm) > 0 and cardinality(b.nm) > 0
      and not (a.nm @> b.nm or b.nm @> a.nm))
  into v_mismatch;

  select coalesce(array_agg(r), '{}') into v_missing
  from unnest(v_required) r where not (r = any(v_received));

  select max(received_at) into v_last from case_documents where case_id = p_case_id;

  v_status := case
    when cardinality(v_unclear) > 0 or v_mismatch then 'Needs review'
    when cardinality(v_expired) > 0 then 'Expired doc'
    when cardinality(v_missing) > 0 then 'Missing docs'
    else 'Complete' end;

  update cases set status = v_status, docs_missing = v_missing,
    issues = case when v_mismatch then 'Names differ across documents' end
  where id = p_case_id;

  return jsonb_build_object('case_id', p_case_id, 'status', v_status,
    'received', v_received, 'missing', v_missing, 'expired', v_expired,
    'unclear', v_unclear, 'name_mismatch', v_mismatch, 'last_doc_at', v_last);
end; $$;


--
-- Name: get_case_files(bigint); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_case_files(p_case_id bigint) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare v jsonb;
begin
  with picked as (
    select distinct on (file_id) file_id, doc_type, file_mime
    from case_documents
    where case_id = p_case_id and file_id is not null and not sent_to_staff
    order by file_id, id),
  marked as (
    update case_documents set sent_to_staff = true
    where case_id = p_case_id and file_id in (select file_id from picked))
  select coalesce(jsonb_agg(jsonb_build_object(
           'file_id', file_id, 'doc_type', doc_type, 'file_mime', file_mime) order by doc_type), '[]')
  into v from picked;
  return v;
end;
$$;


--
-- Name: get_case_for_chat(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.get_case_for_chat(p_chat_id text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare v_case_id bigint; v_docs jsonb;
begin
  select id into v_case_id from cases where customer_chat_id = p_chat_id
  order by opened_at desc limit 1;
  if v_case_id is null then return jsonb_build_object('has_case', false); end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'doc_type', doc_type, 'side', side, 'expiry_date', expiry_date,
           'readable', readable, 'needs_review', needs_review) order by received_at), '[]')
  into v_docs from case_documents where case_id = v_case_id;

  return case_summary(v_case_id) || jsonb_build_object('has_case', true, 'documents', v_docs);
end; $$;


--
-- Name: kb_reset(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.kb_reset() RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
  delete from kb_chunks where id is not null;
$$;


--
-- Name: match_kb(public.vector, integer, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.match_kb(query_embedding public.vector, match_count integer DEFAULT 4, filter jsonb DEFAULT '{}'::jsonb) RETURNS TABLE(id bigint, content text, metadata jsonb, similarity double precision)
    LANGUAGE plpgsql
    AS $$
#variable_conflict use_column
begin
  return query
  select id, content, metadata, 1 - (kb_chunks.embedding <=> query_embedding) as similarity
  from kb_chunks
  where metadata @> filter
  order by kb_chunks.embedding <=> query_embedding
  limit match_count;
end; $$;


--
-- Name: norm_name(text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.norm_name(n text) RETURNS text[]
    LANGUAGE sql IMMUTABLE
    AS $$
  select coalesce(array(
    select t from regexp_split_to_table(
      trim(regexp_replace(lower(coalesce(n,'')), '[^a-z]+', ' ', 'g')), '\s+') t
    where length(t) > 1), '{}')
$$;


--
-- Name: process_documents(text, text, jsonb); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.process_documents(p_chat_id text, p_channel text, p_docs jsonb) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $_$
declare v_case_id bigint;
begin
  perform pg_advisory_xact_lock(hashtext(p_chat_id));

  select id into v_case_id from cases
  where customer_chat_id = p_chat_id and status not in ('Complete','Sent to underwriting')
  order by opened_at desc limit 1;

  if v_case_id is null then
    insert into cases (customer_chat_id, channel, case_type)
    values (p_chat_id, p_channel, 'Renewal') returning id into v_case_id;
  end if;

  insert into case_documents (case_id, doc_type, side, name_on_doc, expiry_date,
       plate_number, chassis_number, confidence, readable, file_mime, file_id, received_at)
  select v_case_id, x.doc_type, x.side, x.name_on_doc, x.expiry_date,
         x.plate_number, x.chassis_number, x.confidence, x.readable, x.file_mime, x.file_id, clock_timestamp()
  from (
    select d->>'doc_type' as doc_type, d->>'side' as side, d->>'name_on_doc' as name_on_doc,
           case when d->>'expiry_date' ~ '^\d{4}-\d{2}-\d{2}$' then (d->>'expiry_date')::date end as expiry_date,
           d->>'plate_number' as plate_number, d->>'chassis_number' as chassis_number,
           coalesce((d->>'confidence')::numeric, 0) as confidence,
           coalesce((d->>'readable')::boolean, false) as readable,
           d->>'file_mime' as file_mime, d->>'file_id' as file_id
    from jsonb_array_elements(p_docs) d
  ) x
  where not exists (                       -- skip exact duplicates already in this case
    select 1 from case_documents c
    where c.case_id = v_case_id
      and c.doc_type = x.doc_type
      and c.side is not distinct from x.side
      and lower(c.name_on_doc) is not distinct from lower(x.name_on_doc)
      and c.expiry_date is not distinct from x.expiry_date
      and c.plate_number is not distinct from x.plate_number
  );

  update cases set last_customer_msg_at = now() where id = v_case_id;
  return case_summary(v_case_id);
end;
$_$;


--
-- Name: rls_auto_enable(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.rls_auto_enable() RETURNS event_trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
  cmd record;
  tbl name;
BEGIN
  FOR cmd IN
    SELECT *
    FROM pg_event_trigger_ddl_commands()
    WHERE command_tag IN ('CREATE TABLE', 'CREATE TABLE AS', 'SELECT INTO')
      AND object_type IN ('table','partitioned table')
  LOOP
     IF cmd.schema_name IS NOT NULL AND cmd.schema_name IN ('public') AND cmd.schema_name NOT IN ('pg_catalog','information_schema') AND cmd.schema_name NOT LIKE 'pg_toast%' AND cmd.schema_name NOT LIKE 'pg_temp%' THEN
      BEGIN
        SELECT c.relname INTO tbl FROM pg_catalog.pg_class c WHERE c.oid = cmd.objid;
        EXECUTE format('alter table if exists %I.%I enable row level security', cmd.schema_name, tbl);
        RAISE LOG 'rls_auto_enable: enabled RLS on %', cmd.object_identity;
      EXCEPTION
        WHEN OTHERS THEN
          RAISE LOG 'rls_auto_enable: failed to enable RLS on %', cmd.object_identity;
      END;
     ELSE
        RAISE LOG 'rls_auto_enable: skip % (either system schema or not in enforced list: %.)', cmd.object_identity, cmd.schema_name;
     END IF;
  END LOOP;
END;
$$;


--
-- Name: staff_should_alert(bigint, text); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.staff_should_alert(p_case_id bigint, p_status text) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$
declare v_prev text; v_new boolean;
begin
  select last_alert_status into v_prev from cases where id = p_case_id for update;
  select exists (select 1 from case_documents
                 where case_id = p_case_id and file_id is not null and not sent_to_staff) into v_new;
  if p_status in ('Complete','Needs review') and (v_prev is distinct from p_status or v_new) then
    update cases set last_alert_status = p_status where id = p_case_id;
    return jsonb_build_object('alert', true);
  end if;
  return jsonb_build_object('alert', false);
end;
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: case_documents; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.case_documents (
    id bigint NOT NULL,
    case_id bigint,
    doc_type text,
    side text,
    name_on_doc text,
    expiry_date date,
    plate_number text,
    chassis_number text,
    confidence numeric(3,2),
    readable boolean,
    needs_review boolean GENERATED ALWAYS AS (((confidence < 0.7) OR (readable = false))) STORED,
    file_mime text,
    received_at timestamp with time zone DEFAULT now(),
    file_id text,
    sent_to_staff boolean DEFAULT false
);


--
-- Name: case_documents_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.case_documents_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: case_documents_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.case_documents_id_seq OWNED BY public.case_documents.id;


--
-- Name: case_overview; Type: VIEW; Schema: public; Owner: -
--

CREATE VIEW public.case_overview AS
SELECT
    NULL::bigint AS case_id,
    NULL::text AS channel,
    NULL::text AS case_type,
    NULL::text AS status,
    NULL::text[] AS docs_missing,
    NULL::text AS issues,
    NULL::timestamp with time zone AS opened_at,
    NULL::timestamp with time zone AS last_customer_msg_at,
    NULL::bigint AS documents,
    NULL::text AS doc_types;


--
-- Name: cases; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.cases (
    id bigint NOT NULL,
    customer_phone text,
    customer_email text,
    customer_name text,
    company_name text,
    channel text,
    client_type text DEFAULT 'Individual'::text,
    case_type text DEFAULT 'Renewal'::text,
    status text DEFAULT 'New'::text,
    docs_missing text[] DEFAULT '{}'::text[],
    issues text,
    policy_expiry date,
    last_customer_msg_at timestamp with time zone,
    last_chase_at timestamp with time zone,
    opened_at timestamp with time zone DEFAULT now(),
    customer_chat_id text,
    last_alert_status text,
    CONSTRAINT cases_channel_check CHECK ((channel = ANY (ARRAY['WhatsApp'::text, 'Email'::text, 'Telegram'::text]))),
    CONSTRAINT cases_client_type_check CHECK ((client_type = ANY (ARRAY['Individual'::text, 'Company'::text]))),
    CONSTRAINT cases_status_check CHECK ((status = ANY (ARRAY['New'::text, 'Missing docs'::text, 'Expired doc'::text, 'Needs review'::text, 'Complete'::text, 'Sent to underwriting'::text])))
);


--
-- Name: cases_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.cases_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: cases_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.cases_id_seq OWNED BY public.cases.id;


--
-- Name: kb_chunks; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.kb_chunks (
    id bigint NOT NULL,
    content text,
    metadata jsonb,
    embedding public.vector
);


--
-- Name: kb_chunks_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.kb_chunks_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: kb_chunks_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.kb_chunks_id_seq OWNED BY public.kb_chunks.id;


--
-- Name: rules; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rules (
    case_type text NOT NULL,
    required_docs text[] NOT NULL,
    optional_docs text[] DEFAULT '{}'::text[],
    checks text,
    allow_expired text[] DEFAULT '{}'::text[]
);


--
-- Name: case_documents id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_documents ALTER COLUMN id SET DEFAULT nextval('public.case_documents_id_seq'::regclass);


--
-- Name: cases id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases ALTER COLUMN id SET DEFAULT nextval('public.cases_id_seq'::regclass);


--
-- Name: kb_chunks id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.kb_chunks ALTER COLUMN id SET DEFAULT nextval('public.kb_chunks_id_seq'::regclass);


--
-- Name: case_documents case_documents_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_documents
    ADD CONSTRAINT case_documents_pkey PRIMARY KEY (id);


--
-- Name: cases cases_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_pkey PRIMARY KEY (id);


--
-- Name: kb_chunks kb_chunks_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.kb_chunks
    ADD CONSTRAINT kb_chunks_pkey PRIMARY KEY (id);


--
-- Name: rules rules_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rules
    ADD CONSTRAINT rules_pkey PRIMARY KEY (case_type);


--
-- Name: case_overview _RETURN; Type: RULE; Schema: public; Owner: -
--

CREATE OR REPLACE VIEW public.case_overview WITH (security_invoker='true') AS
 SELECT c.id AS case_id,
    c.channel,
    c.case_type,
    c.status,
    c.docs_missing,
    c.issues,
    c.opened_at,
    c.last_customer_msg_at,
    count(d.id) AS documents,
    string_agg(DISTINCT d.doc_type, ', '::text) AS doc_types
   FROM (public.cases c
     LEFT JOIN public.case_documents d ON ((d.case_id = c.id)))
  GROUP BY c.id
  ORDER BY c.opened_at DESC;


--
-- Name: case_documents case_documents_case_id_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.case_documents
    ADD CONSTRAINT case_documents_case_id_fkey FOREIGN KEY (case_id) REFERENCES public.cases(id) ON DELETE CASCADE;


--
-- Name: cases cases_case_type_fkey; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.cases
    ADD CONSTRAINT cases_case_type_fkey FOREIGN KEY (case_type) REFERENCES public.rules(case_type);


--
-- Name: case_documents; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.case_documents ENABLE ROW LEVEL SECURITY;

--
-- Name: cases; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.cases ENABLE ROW LEVEL SECURITY;

--
-- Name: kb_chunks; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.kb_chunks ENABLE ROW LEVEL SECURITY;

--
-- Name: rules; Type: ROW SECURITY; Schema: public; Owner: -
--

ALTER TABLE public.rules ENABLE ROW LEVEL SECURITY;

--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: -
--

GRANT USAGE ON SCHEMA public TO postgres;
GRANT USAGE ON SCHEMA public TO anon;
GRANT USAGE ON SCHEMA public TO authenticated;
GRANT USAGE ON SCHEMA public TO service_role;


--
-- Name: FUNCTION case_summary(p_case_id bigint); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.case_summary(p_case_id bigint) FROM PUBLIC;
GRANT ALL ON FUNCTION public.case_summary(p_case_id bigint) TO service_role;


--
-- Name: FUNCTION get_case_files(p_case_id bigint); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.get_case_files(p_case_id bigint) FROM PUBLIC;
GRANT ALL ON FUNCTION public.get_case_files(p_case_id bigint) TO service_role;


--
-- Name: FUNCTION get_case_for_chat(p_chat_id text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.get_case_for_chat(p_chat_id text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.get_case_for_chat(p_chat_id text) TO service_role;


--
-- Name: FUNCTION kb_reset(); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.kb_reset() FROM PUBLIC;
GRANT ALL ON FUNCTION public.kb_reset() TO service_role;


--
-- Name: FUNCTION match_kb(query_embedding public.vector, match_count integer, filter jsonb); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.match_kb(query_embedding public.vector, match_count integer, filter jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION public.match_kb(query_embedding public.vector, match_count integer, filter jsonb) TO service_role;


--
-- Name: FUNCTION norm_name(n text); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.norm_name(n text) TO anon;
GRANT ALL ON FUNCTION public.norm_name(n text) TO authenticated;
GRANT ALL ON FUNCTION public.norm_name(n text) TO service_role;


--
-- Name: FUNCTION process_documents(p_chat_id text, p_channel text, p_docs jsonb); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.process_documents(p_chat_id text, p_channel text, p_docs jsonb) FROM PUBLIC;
GRANT ALL ON FUNCTION public.process_documents(p_chat_id text, p_channel text, p_docs jsonb) TO service_role;


--
-- Name: FUNCTION rls_auto_enable(); Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON FUNCTION public.rls_auto_enable() TO anon;
GRANT ALL ON FUNCTION public.rls_auto_enable() TO authenticated;
GRANT ALL ON FUNCTION public.rls_auto_enable() TO service_role;


--
-- Name: FUNCTION staff_should_alert(p_case_id bigint, p_status text); Type: ACL; Schema: public; Owner: -
--

REVOKE ALL ON FUNCTION public.staff_should_alert(p_case_id bigint, p_status text) FROM PUBLIC;
GRANT ALL ON FUNCTION public.staff_should_alert(p_case_id bigint, p_status text) TO service_role;


--
-- Name: TABLE case_documents; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.case_documents TO anon;
GRANT ALL ON TABLE public.case_documents TO authenticated;
GRANT ALL ON TABLE public.case_documents TO service_role;


--
-- Name: SEQUENCE case_documents_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.case_documents_id_seq TO anon;
GRANT ALL ON SEQUENCE public.case_documents_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.case_documents_id_seq TO service_role;


--
-- Name: TABLE case_overview; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.case_overview TO service_role;


--
-- Name: TABLE cases; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.cases TO anon;
GRANT ALL ON TABLE public.cases TO authenticated;
GRANT ALL ON TABLE public.cases TO service_role;


--
-- Name: SEQUENCE cases_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.cases_id_seq TO anon;
GRANT ALL ON SEQUENCE public.cases_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.cases_id_seq TO service_role;


--
-- Name: TABLE kb_chunks; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.kb_chunks TO anon;
GRANT ALL ON TABLE public.kb_chunks TO authenticated;
GRANT ALL ON TABLE public.kb_chunks TO service_role;


--
-- Name: SEQUENCE kb_chunks_id_seq; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON SEQUENCE public.kb_chunks_id_seq TO anon;
GRANT ALL ON SEQUENCE public.kb_chunks_id_seq TO authenticated;
GRANT ALL ON SEQUENCE public.kb_chunks_id_seq TO service_role;


--
-- Name: TABLE rules; Type: ACL; Schema: public; Owner: -
--

GRANT ALL ON TABLE public.rules TO anon;
GRANT ALL ON TABLE public.rules TO authenticated;
GRANT ALL ON TABLE public.rules TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON SEQUENCES TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON SEQUENCES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON SEQUENCES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON SEQUENCES TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR FUNCTIONS; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR FUNCTIONS; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON FUNCTIONS TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON FUNCTIONS TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON FUNCTIONS TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON FUNCTIONS TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO service_role;


--
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: public; Owner: -
--

ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON TABLES TO postgres;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON TABLES TO anon;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON TABLES TO authenticated;
ALTER DEFAULT PRIVILEGES FOR ROLE supabase_admin IN SCHEMA public GRANT ALL ON TABLES TO service_role;


--
-- PostgreSQL database dump complete
--

\unrestrict dz7PrR30tUvWzYutKuhbuBtHpBSgbe4zmses4h6he7mgiJSZfcqLVn2Poptld0S

