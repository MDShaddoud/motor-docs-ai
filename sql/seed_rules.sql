--
-- PostgreSQL database dump
--

\restrict 51xA2BSTS00NIbFcLVangmrOVqFBuekiYiUs9rc3ndAsx6tnCnqHsSrHdV9uToC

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
-- Data for Name: rules; Type: TABLE DATA; Schema: public; Owner: -
--

COPY public.rules (case_type, required_docs, optional_docs, checks, allow_expired) FROM stdin;
New car	{"Showroom invoice",VCC,"Driving licence","Emirates ID"}	{}	Invoice name = Emirates ID name	{}
Used car	{Mulkiya,"Sale agreement","Driving licence","Emirates ID"}	{}	Plate/chassis match sale agreement	{}
Financed	{Mulkiya,"Driving licence","Emirates ID","Bank NOC"}	{"No-claims certificate"}	Confirm with team	{}
Renewal	{Mulkiya,"Driving licence","Emirates ID"}	{"No-claims certificate"}	All valid; same name on all docs	{Mulkiya}
Lapsed	{Mulkiya,"Driving licence","Emirates ID","Vehicle photo"}	{"No-claims certificate"}	Lapse > 13 months = no-claims discount lost	{Mulkiya}
\.


--
-- PostgreSQL database dump complete
--

\unrestrict 51xA2BSTS00NIbFcLVangmrOVqFBuekiYiUs9rc3ndAsx6tnCnqHsSrHdV9uToC

