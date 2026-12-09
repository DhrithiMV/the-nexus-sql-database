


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






CREATE EXTENSION IF NOT EXISTS "vector" WITH SCHEMA "public";






CREATE TYPE "public"."nexus_role" AS ENUM (
    'student',
    'admin'
);


ALTER TYPE "public"."nexus_role" OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_or_create_company"("company_name_input" "text") RETURNS integer
    LANGUAGE "plpgsql"
    AS $$
DECLARE
    result_id INTEGER;
BEGIN
    SELECT company_id INTO result_id FROM companies WHERE LOWER(TRIM(name)) = LOWER(TRIM(company_name_input));
    IF result_id IS NULL THEN
        INSERT INTO companies (name) VALUES (TRIM(company_name_input)) RETURNING company_id INTO result_id;
    END IF;
    RETURN result_id;
END;
$$;


ALTER FUNCTION "public"."get_or_create_company"("company_name_input" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_proficiency_level_id"("prof_code" "text") RETURNS integer
    LANGUAGE "plpgsql" STABLE
    AS $$
DECLARE
    result_id INTEGER;
BEGIN
    SELECT proficiency_level_id INTO result_id FROM proficiency_levels WHERE UPPER(TRIM(proficiency_code)) = UPPER(TRIM(prof_code)) LIMIT 1;
    IF result_id IS NULL THEN
        RAISE EXCEPTION 'Proficiency code not found: "%"', prof_code;
    END IF;
    RETURN result_id;
END;
$$;


ALTER FUNCTION "public"."get_proficiency_level_id"("prof_code" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."get_skill_set_id"("skill_name" "text") RETURNS integer
    LANGUAGE "plpgsql" STABLE
    AS $$
DECLARE
    result_id INTEGER;
BEGIN
    SELECT skill_set_id INTO result_id FROM skill_set_master WHERE LOWER(TRIM(skill_set_name)) = LOWER(TRIM(skill_name));
    IF result_id IS NULL THEN
        RAISE EXCEPTION 'Skill area not found: "%"', skill_name;
    END IF;
    RETURN result_id;
END;
$$;


ALTER FUNCTION "public"."get_skill_set_id"("skill_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."match_companies"("query_embedding" "public"."vector", "match_threshold" double precision, "match_count" integer) RETURNS TABLE("company_id" bigint, "name" "text", "similarity" double precision)
    LANGUAGE "sql" STABLE
    AS $$
  SELECT
    companies.company_id,
    companies.name,
    1 - (companies.embedding <=> query_embedding) AS similarity
  FROM companies
  WHERE 1 - (companies.embedding <=> query_embedding) > match_threshold
  ORDER BY companies.embedding <=> query_embedding
  LIMIT match_count;
$$;


ALTER FUNCTION "public"."match_companies"("query_embedding" "public"."vector", "match_threshold" double precision, "match_count" integer) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."parse_level_number"("level_text" "text") RETURNS integer
    LANGUAGE "plpgsql" IMMUTABLE
    AS $$
DECLARE
    level_num INTEGER;
    cleaned_text TEXT;
BEGIN
    cleaned_text := TRIM(level_text);
    cleaned_text := REGEXP_REPLACE(cleaned_text, '^[Ll]evel\s*', '', 'i');
    cleaned_text := REGEXP_REPLACE(cleaned_text, '[^0-9]', '', 'g');
    IF cleaned_text = '' OR cleaned_text IS NULL THEN
        RAISE EXCEPTION 'Invalid level format: "%". Expected "Level X" or a number 1-10.', level_text;
    END IF;
    level_num := cleaned_text::INTEGER;
    IF level_num < 1 OR level_num > 10 THEN
        RAISE EXCEPTION 'Level must be between 1 and 10. Got: %', level_num;
    END IF;
    RETURN level_num;
END;
$$;


ALTER FUNCTION "public"."parse_level_number"("level_text" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."parse_skill_value"("skill_value" "text") RETURNS TABLE("required_level" integer, "proficiency_code" "text")
    LANGUAGE "plpgsql" IMMUTABLE
    AS $$
DECLARE
    parts TEXT[];
    cleaned_value TEXT;
BEGIN
    IF skill_value IS NULL OR TRIM(skill_value) = '' THEN RETURN; END IF;
    cleaned_value := TRIM(skill_value);
    cleaned_value := REGEXP_REPLACE(cleaned_value, '\s*[–—-]\s*', '-', 'g');
    parts := STRING_TO_ARRAY(cleaned_value, '-');
    IF array_length(parts, 1) < 2 THEN
        RAISE EXCEPTION 'Invalid skill value format: "%". Expected "level-proficiency_code" (e.g., "5-AP")', skill_value;
    END IF;
    required_level := parse_level_number(TRIM(parts[1]));
    proficiency_code := TRIM(parts[2]);
    RETURN NEXT;
END;
$$;


ALTER FUNCTION "public"."parse_skill_value"("skill_value" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."process_staging_company_skill_levels"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
DECLARE
    v_company_id INTEGER; v_skill_set_id INTEGER; v_required_level INTEGER; v_proficiency_code TEXT; v_proficiency_level_id INTEGER; skill_mapping RECORD;
BEGIN
    IF NEW.processed = TRUE THEN RETURN NEW; END IF;
    BEGIN
        v_company_id := get_or_create_company(NEW.companies);
        FOR skill_mapping IN SELECT skill_name, skill_value FROM (VALUES 
            ('Coding', NEW.coding), ('Data Structures and Algorithms', NEW.data_structures_and_algorithms), 
            ('Object-Oriented Programming and Design', NEW.object_oriented_programming_and_design), 
            ('Aptitude and Problem Solving', NEW.aptitude_and_problem_solving), ('Communication Skills', NEW.communication_skills), 
            ('AI Native Engineering', NEW.ai_native_engineering), ('DevOps and Cloud', NEW.devops_and_cloud), 
            ('SQL and Design', NEW.sql_and_design), ('Software Engineering', NEW.software_engineering), 
            ('System Design and Architecture', NEW.system_design_and_architecture), ('Computer Networking', NEW.computer_networking), 
            ('Operating System', NEW.operating_system)
        ) AS t(skill_name, skill_value) WHERE skill_value IS NOT NULL AND TRIM(skill_value) != '' LOOP
            v_skill_set_id := get_skill_set_id(skill_mapping.skill_name);
            SELECT pv.required_level, pv.proficiency_code INTO v_required_level, v_proficiency_code FROM parse_skill_value(skill_mapping.skill_value) pv;
            v_proficiency_level_id := get_proficiency_level_id(v_proficiency_code);
            INSERT INTO company_skill_levels (company_id, skill_set_id, required_level, required_proficiency_level_id)
            VALUES (v_company_id, v_skill_set_id, v_required_level, v_proficiency_level_id)
            ON CONFLICT (company_id, skill_set_id) DO UPDATE SET required_level = EXCLUDED.required_level, required_proficiency_level_id = EXCLUDED.required_proficiency_level_id;
        END LOOP;
        NEW.processed := TRUE; NEW.processed_at := NOW(); NEW.error_message := NULL;
    EXCEPTION WHEN OTHERS THEN
        NEW.processed := FALSE; NEW.error_message := SQLERRM;
    END;
    RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."process_staging_company_skill_levels"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."process_staging_skill_topics"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
DECLARE
    v_skill_set_id INTEGER; v_level_number INTEGER; v_topic TEXT; v_topics TEXT[];
BEGIN
    IF NEW.processed = TRUE THEN RETURN NEW; END IF;
    BEGIN
        v_skill_set_id := get_skill_set_id(NEW.skill_area);
        v_level_number := parse_level_number(NEW.levels);
        v_topics := STRING_TO_ARRAY(NEW.topics, ';');
        FOREACH v_topic IN ARRAY v_topics LOOP
            v_topic := TRIM(v_topic);
            IF v_topic IS NOT NULL AND v_topic != '' THEN
                INSERT INTO skill_set_topics (skill_set_id, level_number, topics)
                VALUES (v_skill_set_id, v_level_number, v_topic) ON CONFLICT (skill_set_id, level_number, topics) DO NOTHING;
            END IF;
        END LOOP;
        NEW.processed := TRUE; NEW.processed_at := NOW(); NEW.error_message := NULL;
    EXCEPTION WHEN OTHERS THEN
        NEW.processed := FALSE; NEW.error_message := SQLERRM;
    END;
    RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."process_staging_skill_topics"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."update_modified_column"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
BEGIN
    NEW.updated_at = now();
    RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."update_modified_column"() OWNER TO "postgres";

SET default_tablespace = '';

SET default_table_access_method = "heap";


CREATE TABLE IF NOT EXISTS "public"."companies" (
    "company_id" integer NOT NULL,
    "name" "text",
    "short_name" "text",
    "logo_url" "text",
    "category" "text",
    "incorporation_year" "text",
    "overview_text" "text",
    "nature_of_company" "text",
    "headquarters_address" "text",
    "operating_countries" "text",
    "office_count" "text",
    "office_locations" "text",
    "employee_size" "text",
    "vision_statement" "text",
    "mission_statement" "text",
    "core_values" "text",
    "history_timeline" "text",
    "recent_news" "text",
    "website_url" "text",
    "linkedin_url" "text",
    "twitter_handle" "text",
    "facebook_url" "text",
    "instagram_url" "text",
    "primary_contact_email" "text",
    "primary_phone_number" "text",
    "regulatory_status" "text",
    "legal_issues" "text",
    "esg_ratings" "text",
    "supply_chain_dependencies" "text",
    "geopolitical_risks" "text",
    "macro_risks" "text",
    "carbon_footprint" "text",
    "ethical_sourcing" "text",
    "marketing_video_url" "text",
    "customer_testimonials" "text",
    "embedding" "public"."vector"(1536)
);


ALTER TABLE "public"."companies" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."companies_company_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."companies_company_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."companies_company_id_seq" OWNED BY "public"."companies"."company_id";



CREATE TABLE IF NOT EXISTS "public"."company_brand_reputation" (
    "company_id" integer NOT NULL,
    "website_quality" "text",
    "website_rating" "text",
    "website_traffic_rank" "text",
    "social_media_followers" "text",
    "glassdoor_rating" "text",
    "indeed_rating" "text",
    "google_rating" "text",
    "awards_recognitions" "text",
    "brand_sentiment_score" "text",
    "event_participation" "text"
);


ALTER TABLE "public"."company_brand_reputation" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."company_business" (
    "company_id" integer NOT NULL,
    "pain_points_addressed" "text",
    "focus_sectors" "text",
    "offerings_description" "text",
    "top_customers" "text",
    "core_value_proposition" "text",
    "unique_differentiators" "text",
    "competitive_advantages" "text",
    "weaknesses_gaps" "text",
    "key_challenges_needs" "text",
    "key_competitors" "text",
    "market_share_percentage" "text",
    "sales_motion" "text",
    "customer_concentration_risk" "text",
    "exit_strategy_history" "text",
    "benchmark_vs_peers" "text",
    "future_projections" "text",
    "strategic_priorities" "text",
    "industry_associations" "text",
    "case_studies" "text",
    "go_to_market_strategy" "text",
    "innovation_roadmap" "text",
    "product_pipeline" "text",
    "tam" "text",
    "sam" "text",
    "som" "text"
);


ALTER TABLE "public"."company_business" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."company_compensation" (
    "company_id" integer NOT NULL,
    "leave_policy" "text",
    "health_support" "text",
    "fixed_vs_variable_pay" "text",
    "bonus_predictability" "text",
    "esops_incentives" "text",
    "family_health_insurance" "text",
    "relocation_support" "text",
    "lifestyle_benefits" "text"
);


ALTER TABLE "public"."company_compensation" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."company_culture" (
    "company_id" integer NOT NULL,
    "hiring_velocity" "text",
    "employee_turnover" "text",
    "avg_retention_tenure" "text",
    "diversity_metrics" "text",
    "work_culture_summary" "text",
    "manager_quality" "text",
    "psychological_safety" "text",
    "feedback_culture" "text",
    "diversity_inclusion_score" "text",
    "ethical_standards" "text",
    "burnout_risk" "text",
    "layoff_history" "text",
    "mission_clarity" "text",
    "sustainability_csr" "text",
    "crisis_behavior" "text"
);


ALTER TABLE "public"."company_culture" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."company_financials" (
    "company_id" integer NOT NULL,
    "annual_revenue" "text",
    "annual_profit" "text",
    "revenue_mix" "text",
    "valuation" "text",
    "yoy_growth_rate" "text",
    "profitability_status" "text",
    "key_investors" "text",
    "recent_funding_rounds" "text",
    "total_capital_raised" "text",
    "customer_acquisition_cost" "text",
    "customer_lifetime_value" "text",
    "cac_ltv_ratio" "text",
    "churn_rate" "text",
    "net_promoter_score" "text",
    "burn_rate" "text",
    "runway_months" "text",
    "burn_multiplier" "text"
);


ALTER TABLE "public"."company_financials" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."company_logistics" (
    "company_id" integer NOT NULL,
    "remote_policy_details" "text",
    "typical_hours" "text",
    "overtime_expectations" "text",
    "weekend_work" "text",
    "flexibility_level" "text",
    "location_centrality" "text",
    "public_transport_access" "text",
    "cab_policy" "text",
    "airport_commute_time" "text",
    "office_zone_type" "text",
    "area_safety" "text",
    "safety_policies" "text",
    "infrastructure_safety" "text",
    "emergency_preparedness" "text"
);


ALTER TABLE "public"."company_logistics" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."company_people" (
    "company_id" integer NOT NULL,
    "ceo_name" "text",
    "ceo_linkedin_url" "text",
    "key_leaders" "text",
    "warm_intro_pathways" "text",
    "decision_maker_access" "text",
    "contact_person_name" "text",
    "contact_person_title" "text",
    "contact_person_email" "text",
    "contact_person_phone" "text",
    "board_members" "text"
);


ALTER TABLE "public"."company_people" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."company_skill" (
    "id" integer NOT NULL,
    "company_id" integer,
    "company_name" "text" NOT NULL,
    "skill_category" "text",
    "skill_name" "text",
    "level" "text",
    "relevance_score" numeric
);


ALTER TABLE "public"."company_skill" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."company_skill_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."company_skill_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."company_skill_id_seq" OWNED BY "public"."company_skill"."id";



CREATE TABLE IF NOT EXISTS "public"."company_skill_levels" (
    "id" integer NOT NULL,
    "company_id" integer NOT NULL,
    "skill_set_id" integer NOT NULL,
    "required_level" integer NOT NULL,
    "required_proficiency_level_id" integer NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "company_skill_levels_required_level_check" CHECK ((("required_level" >= 1) AND ("required_level" <= 10)))
);


ALTER TABLE "public"."company_skill_levels" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."company_skill_levels_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."company_skill_levels_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."company_skill_levels_id_seq" OWNED BY "public"."company_skill_levels"."id";



CREATE TABLE IF NOT EXISTS "public"."company_talent_growth" (
    "company_id" integer NOT NULL,
    "training_spend" "text",
    "onboarding_quality" "text",
    "learning_culture" "text",
    "exposure_quality" "text",
    "mentorship_availability" "text",
    "internal_mobility" "text",
    "promotion_clarity" "text",
    "tools_access" "text",
    "role_clarity" "text",
    "early_ownership" "text",
    "work_impact" "text",
    "execution_thinking_balance" "text",
    "automation_level" "text",
    "cross_functional_exposure" "text",
    "company_maturity" "text",
    "brand_value" "text",
    "client_quality" "text",
    "exit_opportunities" "text",
    "skill_relevance" "text",
    "external_recognition" "text",
    "network_strength" "text",
    "global_exposure" "text"
);


ALTER TABLE "public"."company_talent_growth" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."company_technologies" (
    "company_id" integer NOT NULL,
    "technology_partners" "text",
    "intellectual_property" "text",
    "r_and_d_investment" "text",
    "ai_ml_adoption_level" "text",
    "tech_stack" "text",
    "cybersecurity_posture" "text",
    "partnership_ecosystem" "text",
    "tech_adoption_rating" "text"
);


ALTER TABLE "public"."company_technologies" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."hiring_company" (
    "id" integer NOT NULL,
    "company_id" integer,
    "company_name" "text" NOT NULL
);


ALTER TABLE "public"."hiring_company" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."hiring_company_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."hiring_company_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."hiring_company_id_seq" OWNED BY "public"."hiring_company"."id";



CREATE TABLE IF NOT EXISTS "public"."hiring_job_role" (
    "id" integer NOT NULL,
    "hiring_company_id" integer,
    "opportunity_type" "text",
    "role_title" "text",
    "role_category" "text",
    "job_description" "text",
    "compensation" "text",
    "ctc_or_stipend" numeric,
    "bonus" "text",
    "benefits_summary" "text"
);


ALTER TABLE "public"."hiring_job_role" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."hiring_job_role_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."hiring_job_role_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."hiring_job_role_id_seq" OWNED BY "public"."hiring_job_role"."id";



CREATE TABLE IF NOT EXISTS "public"."hiring_round" (
    "id" integer NOT NULL,
    "job_role_id" integer,
    "round_number" integer,
    "round_name" "text",
    "round_category" "text",
    "evaluation_type" "text",
    "assessment_mode" "text"
);


ALTER TABLE "public"."hiring_round" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."hiring_round_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."hiring_round_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."hiring_round_id_seq" OWNED BY "public"."hiring_round"."id";



CREATE TABLE IF NOT EXISTS "public"."hiring_skill_set" (
    "id" integer NOT NULL,
    "hiring_round_id" integer,
    "skill_set_code" "text",
    "typical_questions" "text"
);


ALTER TABLE "public"."hiring_skill_set" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."hiring_skill_set_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."hiring_skill_set_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."hiring_skill_set_id_seq" OWNED BY "public"."hiring_skill_set"."id";



CREATE TABLE IF NOT EXISTS "public"."innovix_competitor" (
    "id" integer NOT NULL,
    "innovix_master_id" integer,
    "competitor_name" "text",
    "competitor_type" "text",
    "core_strength" "text",
    "market_positioning" "text",
    "bet_name" "text",
    "bet_description" "text",
    "innovation_category" "text",
    "futuristic_level" "text",
    "strategic_objective" "text",
    "threat_level" "text"
);


ALTER TABLE "public"."innovix_competitor" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."innovix_competitor_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."innovix_competitor_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."innovix_competitor_id_seq" OWNED BY "public"."innovix_competitor"."id";



CREATE TABLE IF NOT EXISTS "public"."innovix_master" (
    "id" integer NOT NULL,
    "company_id" integer,
    "company_name" "text" NOT NULL,
    "industry" "text",
    "sub_industry" "text",
    "core_business_model" "text",
    "target_market" "text",
    "geographic_focus" "text"
);


ALTER TABLE "public"."innovix_master" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."innovix_master_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."innovix_master_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."innovix_master_id_seq" OWNED BY "public"."innovix_master"."id";



CREATE TABLE IF NOT EXISTS "public"."innovix_pillar" (
    "id" integer NOT NULL,
    "innovix_master_id" integer,
    "cto_vision_statement" "text",
    "pillar_name" "text",
    "pillar_description" "text",
    "focus_area" "text",
    "key_technologies" "text",
    "strategic_risks" "text",
    "strategic_assumptions" "text"
);


ALTER TABLE "public"."innovix_pillar" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."innovix_pillar_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."innovix_pillar_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."innovix_pillar_id_seq" OWNED BY "public"."innovix_pillar"."id";



CREATE TABLE IF NOT EXISTS "public"."innovix_project" (
    "id" integer NOT NULL,
    "innovix_master_id" integer,
    "project_name" "text",
    "problem_statement" "text",
    "target_users" "text",
    "innovation_objective" "text",
    "tier_level" "text",
    "differentiation_factor" "text",
    "aligned_pillar_names" "text",
    "architecture_style" "text",
    "backend_technologies" "text",
    "frontend_technologies" "text",
    "ai_ml_technologies" "text",
    "data_storage_processing" "text",
    "integrations_apis" "text",
    "infrastructure_cloud" "text",
    "security_compliance" "text",
    "primary_use_case" "text",
    "secondary_use_cases" "text",
    "scenario_description" "text",
    "user_journey_summary" "text",
    "business_value" "text",
    "success_metrics" "text"
);


ALTER TABLE "public"."innovix_project" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."innovix_project_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."innovix_project_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."innovix_project_id_seq" OWNED BY "public"."innovix_project"."id";



CREATE TABLE IF NOT EXISTS "public"."innovix_roadmap" (
    "id" integer NOT NULL,
    "innovix_master_id" integer,
    "innovation_theme" "text",
    "problem_statement" "text",
    "target_customer" "text",
    "innovation_type" "text",
    "time_horizon" "text",
    "expected_outcome" "text",
    "required_capabilities" "text",
    "dependent_trend_names" "text"
);


ALTER TABLE "public"."innovix_roadmap" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."innovix_roadmap_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."innovix_roadmap_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."innovix_roadmap_id_seq" OWNED BY "public"."innovix_roadmap"."id";



CREATE TABLE IF NOT EXISTS "public"."innovix_trend" (
    "id" integer NOT NULL,
    "innovix_master_id" integer,
    "trend_name" "text",
    "trend_description" "text",
    "time_horizon_years" numeric,
    "trend_drivers" "text",
    "impact_areas" "text",
    "strategic_importance" "text"
);


ALTER TABLE "public"."innovix_trend" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."innovix_trend_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."innovix_trend_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."innovix_trend_id_seq" OWNED BY "public"."innovix_trend"."id";



CREATE TABLE IF NOT EXISTS "public"."proficiency_levels" (
    "proficiency_level_id" integer NOT NULL,
    "proficiency_name" character varying(50) NOT NULL,
    "proficiency_code" character varying(5) NOT NULL,
    "proficiency_description" "text",
    CONSTRAINT "proficiency_levels_proficiency_level_id_check" CHECK ((("proficiency_level_id" >= 1) AND ("proficiency_level_id" <= 10)))
);


ALTER TABLE "public"."proficiency_levels" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."profiles" (
    "id" "uuid" NOT NULL,
    "role" "public"."nexus_role" DEFAULT 'student'::"public"."nexus_role" NOT NULL,
    "full_name" "text",
    "email" "text" NOT NULL,
    "nexus_id" "text",
    "major" "text",
    "gpa" numeric(4,2),
    "graduation_year" integer,
    "location" "text",
    "bio" "text",
    "interests" "text"[] DEFAULT '{}'::"text"[],
    "skills" "jsonb" DEFAULT '{}'::"jsonb",
    "admin_title" "text",
    "system_level" integer DEFAULT 1,
    "permissions" "text"[] DEFAULT '{}'::"text"[],
    "directives" integer DEFAULT 0,
    "last_sync" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "timezone"('utc'::"text", "now"()) NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "timezone"('utc'::"text", "now"()) NOT NULL
);


ALTER TABLE "public"."profiles" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."skill_set_master" (
    "skill_set_id" integer NOT NULL,
    "skill_set_name" character varying(100) NOT NULL,
    "short_name" character varying(10) NOT NULL,
    "skill_set_description" "text"
);


ALTER TABLE "public"."skill_set_master" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."skill_set_master_skill_set_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."skill_set_master_skill_set_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."skill_set_master_skill_set_id_seq" OWNED BY "public"."skill_set_master"."skill_set_id";



CREATE TABLE IF NOT EXISTS "public"."skill_set_topics" (
    "topic_id" integer NOT NULL,
    "skill_set_id" integer NOT NULL,
    "level_number" integer NOT NULL,
    "topics" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "skill_set_topics_level_number_check" CHECK ((("level_number" >= 1) AND ("level_number" <= 10)))
);


ALTER TABLE "public"."skill_set_topics" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."skill_set_topics_topic_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."skill_set_topics_topic_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."skill_set_topics_topic_id_seq" OWNED BY "public"."skill_set_topics"."topic_id";



CREATE TABLE IF NOT EXISTS "public"."staging_company_skill_levels" (
    "id" integer NOT NULL,
    "companies" "text" NOT NULL,
    "coding" "text",
    "data_structures_and_algorithms" "text",
    "object_oriented_programming_and_design" "text",
    "aptitude_and_problem_solving" "text",
    "communication_skills" "text",
    "ai_native_engineering" "text",
    "devops_and_cloud" "text",
    "sql_and_design" "text",
    "software_engineering" "text",
    "system_design_and_architecture" "text",
    "computer_networking" "text",
    "operating_system" "text",
    "processed" boolean DEFAULT false,
    "processed_at" timestamp with time zone,
    "error_message" "text",
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."staging_company_skill_levels" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."staging_company_skill_levels_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."staging_company_skill_levels_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."staging_company_skill_levels_id_seq" OWNED BY "public"."staging_company_skill_levels"."id";



CREATE TABLE IF NOT EXISTS "public"."staging_skill_topics" (
    "id" integer NOT NULL,
    "skill_area" "text" NOT NULL,
    "levels" "text" NOT NULL,
    "topics" "text" NOT NULL,
    "processed" boolean DEFAULT false,
    "processed_at" timestamp with time zone,
    "error_message" "text",
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."staging_skill_topics" OWNER TO "postgres";


CREATE SEQUENCE IF NOT EXISTS "public"."staging_skill_topics_id_seq"
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE "public"."staging_skill_topics_id_seq" OWNER TO "postgres";


ALTER SEQUENCE "public"."staging_skill_topics_id_seq" OWNED BY "public"."staging_skill_topics"."id";



ALTER TABLE ONLY "public"."companies" ALTER COLUMN "company_id" SET DEFAULT "nextval"('"public"."companies_company_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."company_skill" ALTER COLUMN "id" SET DEFAULT "nextval"('"public"."company_skill_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."company_skill_levels" ALTER COLUMN "id" SET DEFAULT "nextval"('"public"."company_skill_levels_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."hiring_company" ALTER COLUMN "id" SET DEFAULT "nextval"('"public"."hiring_company_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."hiring_job_role" ALTER COLUMN "id" SET DEFAULT "nextval"('"public"."hiring_job_role_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."hiring_round" ALTER COLUMN "id" SET DEFAULT "nextval"('"public"."hiring_round_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."hiring_skill_set" ALTER COLUMN "id" SET DEFAULT "nextval"('"public"."hiring_skill_set_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."innovix_competitor" ALTER COLUMN "id" SET DEFAULT "nextval"('"public"."innovix_competitor_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."innovix_master" ALTER COLUMN "id" SET DEFAULT "nextval"('"public"."innovix_master_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."innovix_pillar" ALTER COLUMN "id" SET DEFAULT "nextval"('"public"."innovix_pillar_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."innovix_project" ALTER COLUMN "id" SET DEFAULT "nextval"('"public"."innovix_project_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."innovix_roadmap" ALTER COLUMN "id" SET DEFAULT "nextval"('"public"."innovix_roadmap_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."innovix_trend" ALTER COLUMN "id" SET DEFAULT "nextval"('"public"."innovix_trend_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."skill_set_master" ALTER COLUMN "skill_set_id" SET DEFAULT "nextval"('"public"."skill_set_master_skill_set_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."skill_set_topics" ALTER COLUMN "topic_id" SET DEFAULT "nextval"('"public"."skill_set_topics_topic_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."staging_company_skill_levels" ALTER COLUMN "id" SET DEFAULT "nextval"('"public"."staging_company_skill_levels_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."staging_skill_topics" ALTER COLUMN "id" SET DEFAULT "nextval"('"public"."staging_skill_topics_id_seq"'::"regclass");



ALTER TABLE ONLY "public"."companies"
    ADD CONSTRAINT "companies_name_key" UNIQUE ("name");



ALTER TABLE ONLY "public"."companies"
    ADD CONSTRAINT "companies_pkey" PRIMARY KEY ("company_id");



ALTER TABLE ONLY "public"."company_brand_reputation"
    ADD CONSTRAINT "company_brand_reputation_pkey" PRIMARY KEY ("company_id");



ALTER TABLE ONLY "public"."company_business"
    ADD CONSTRAINT "company_business_pkey" PRIMARY KEY ("company_id");



ALTER TABLE ONLY "public"."company_compensation"
    ADD CONSTRAINT "company_compensation_pkey" PRIMARY KEY ("company_id");



ALTER TABLE ONLY "public"."company_culture"
    ADD CONSTRAINT "company_culture_pkey" PRIMARY KEY ("company_id");



ALTER TABLE ONLY "public"."company_financials"
    ADD CONSTRAINT "company_financials_pkey" PRIMARY KEY ("company_id");



ALTER TABLE ONLY "public"."company_logistics"
    ADD CONSTRAINT "company_logistics_pkey" PRIMARY KEY ("company_id");



ALTER TABLE ONLY "public"."company_people"
    ADD CONSTRAINT "company_people_pkey" PRIMARY KEY ("company_id");



ALTER TABLE ONLY "public"."company_skill_levels"
    ADD CONSTRAINT "company_skill_levels_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."company_skill"
    ADD CONSTRAINT "company_skill_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."company_talent_growth"
    ADD CONSTRAINT "company_talent_growth_pkey" PRIMARY KEY ("company_id");



ALTER TABLE ONLY "public"."company_technologies"
    ADD CONSTRAINT "company_technologies_pkey" PRIMARY KEY ("company_id");



ALTER TABLE ONLY "public"."hiring_company"
    ADD CONSTRAINT "hiring_company_company_name_key" UNIQUE ("company_name");



ALTER TABLE ONLY "public"."hiring_company"
    ADD CONSTRAINT "hiring_company_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."hiring_job_role"
    ADD CONSTRAINT "hiring_job_role_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."hiring_round"
    ADD CONSTRAINT "hiring_round_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."hiring_skill_set"
    ADD CONSTRAINT "hiring_skill_set_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."innovix_competitor"
    ADD CONSTRAINT "innovix_competitor_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."innovix_master"
    ADD CONSTRAINT "innovix_master_company_name_key" UNIQUE ("company_name");



ALTER TABLE ONLY "public"."innovix_master"
    ADD CONSTRAINT "innovix_master_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."innovix_pillar"
    ADD CONSTRAINT "innovix_pillar_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."innovix_project"
    ADD CONSTRAINT "innovix_project_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."innovix_roadmap"
    ADD CONSTRAINT "innovix_roadmap_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."innovix_trend"
    ADD CONSTRAINT "innovix_trend_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."proficiency_levels"
    ADD CONSTRAINT "proficiency_levels_pkey" PRIMARY KEY ("proficiency_level_id");



ALTER TABLE ONLY "public"."profiles"
    ADD CONSTRAINT "profiles_email_key" UNIQUE ("email");



ALTER TABLE ONLY "public"."profiles"
    ADD CONSTRAINT "profiles_nexus_id_key" UNIQUE ("nexus_id");



ALTER TABLE ONLY "public"."profiles"
    ADD CONSTRAINT "profiles_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."skill_set_master"
    ADD CONSTRAINT "skill_set_master_pkey" PRIMARY KEY ("skill_set_id");



ALTER TABLE ONLY "public"."skill_set_master"
    ADD CONSTRAINT "skill_set_master_short_name_key" UNIQUE ("short_name");



ALTER TABLE ONLY "public"."skill_set_master"
    ADD CONSTRAINT "skill_set_master_skill_set_name_key" UNIQUE ("skill_set_name");



ALTER TABLE ONLY "public"."skill_set_topics"
    ADD CONSTRAINT "skill_set_topics_pkey" PRIMARY KEY ("topic_id");



ALTER TABLE ONLY "public"."staging_company_skill_levels"
    ADD CONSTRAINT "staging_company_skill_levels_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."staging_skill_topics"
    ADD CONSTRAINT "staging_skill_topics_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."company_skill_levels"
    ADD CONSTRAINT "unique_company_skill" UNIQUE ("company_id", "skill_set_id");



ALTER TABLE ONLY "public"."skill_set_topics"
    ADD CONSTRAINT "unique_topic_per_skill_level" UNIQUE ("skill_set_id", "level_number", "topics");



CREATE INDEX "companies_embedding_idx" ON "public"."companies" USING "hnsw" ("embedding" "public"."vector_cosine_ops");



CREATE INDEX "idx_company_skill_levels_company" ON "public"."company_skill_levels" USING "btree" ("company_id");



CREATE INDEX "idx_company_skill_levels_skill" ON "public"."company_skill_levels" USING "btree" ("skill_set_id");



CREATE INDEX "idx_proficiency_code" ON "public"."proficiency_levels" USING "btree" ("proficiency_code");



CREATE INDEX "idx_skill_set_name" ON "public"."skill_set_master" USING "btree" ("skill_set_name");



CREATE INDEX "idx_skill_set_short_name" ON "public"."skill_set_master" USING "btree" ("short_name");



CREATE INDEX "idx_skill_set_topics_level" ON "public"."skill_set_topics" USING "btree" ("level_number");



CREATE INDEX "idx_skill_set_topics_skill" ON "public"."skill_set_topics" USING "btree" ("skill_set_id");



CREATE INDEX "idx_staging_company_skill_levels_unprocessed" ON "public"."staging_company_skill_levels" USING "btree" ("processed") WHERE ("processed" = false);



CREATE INDEX "idx_staging_skill_topics_unprocessed" ON "public"."staging_skill_topics" USING "btree" ("processed") WHERE ("processed" = false);



CREATE OR REPLACE TRIGGER "trg_process_staging_company_skill_levels" BEFORE INSERT ON "public"."staging_company_skill_levels" FOR EACH ROW EXECUTE FUNCTION "public"."process_staging_company_skill_levels"();



CREATE OR REPLACE TRIGGER "trg_process_staging_skill_topics" BEFORE INSERT ON "public"."staging_skill_topics" FOR EACH ROW EXECUTE FUNCTION "public"."process_staging_skill_topics"();



CREATE OR REPLACE TRIGGER "update_profiles_modtime" BEFORE UPDATE ON "public"."profiles" FOR EACH ROW EXECUTE FUNCTION "public"."update_modified_column"();



ALTER TABLE ONLY "public"."company_brand_reputation"
    ADD CONSTRAINT "company_brand_reputation_company_id_fkey" FOREIGN KEY ("company_id") REFERENCES "public"."companies"("company_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."company_business"
    ADD CONSTRAINT "company_business_company_id_fkey" FOREIGN KEY ("company_id") REFERENCES "public"."companies"("company_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."company_compensation"
    ADD CONSTRAINT "company_compensation_company_id_fkey" FOREIGN KEY ("company_id") REFERENCES "public"."companies"("company_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."company_culture"
    ADD CONSTRAINT "company_culture_company_id_fkey" FOREIGN KEY ("company_id") REFERENCES "public"."companies"("company_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."company_financials"
    ADD CONSTRAINT "company_financials_company_id_fkey" FOREIGN KEY ("company_id") REFERENCES "public"."companies"("company_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."company_logistics"
    ADD CONSTRAINT "company_logistics_company_id_fkey" FOREIGN KEY ("company_id") REFERENCES "public"."companies"("company_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."company_people"
    ADD CONSTRAINT "company_people_company_id_fkey" FOREIGN KEY ("company_id") REFERENCES "public"."companies"("company_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."company_skill"
    ADD CONSTRAINT "company_skill_company_id_fkey" FOREIGN KEY ("company_id") REFERENCES "public"."companies"("company_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."company_skill_levels"
    ADD CONSTRAINT "company_skill_levels_company_id_fkey" FOREIGN KEY ("company_id") REFERENCES "public"."companies"("company_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."company_skill_levels"
    ADD CONSTRAINT "company_skill_levels_required_proficiency_level_id_fkey" FOREIGN KEY ("required_proficiency_level_id") REFERENCES "public"."proficiency_levels"("proficiency_level_id");



ALTER TABLE ONLY "public"."company_skill_levels"
    ADD CONSTRAINT "company_skill_levels_skill_set_id_fkey" FOREIGN KEY ("skill_set_id") REFERENCES "public"."skill_set_master"("skill_set_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."company_talent_growth"
    ADD CONSTRAINT "company_talent_growth_company_id_fkey" FOREIGN KEY ("company_id") REFERENCES "public"."companies"("company_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."company_technologies"
    ADD CONSTRAINT "company_technologies_company_id_fkey" FOREIGN KEY ("company_id") REFERENCES "public"."companies"("company_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."hiring_company"
    ADD CONSTRAINT "hiring_company_company_id_fkey" FOREIGN KEY ("company_id") REFERENCES "public"."companies"("company_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."hiring_job_role"
    ADD CONSTRAINT "hiring_job_role_hiring_company_id_fkey" FOREIGN KEY ("hiring_company_id") REFERENCES "public"."hiring_company"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."hiring_round"
    ADD CONSTRAINT "hiring_round_job_role_id_fkey" FOREIGN KEY ("job_role_id") REFERENCES "public"."hiring_job_role"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."hiring_skill_set"
    ADD CONSTRAINT "hiring_skill_set_hiring_round_id_fkey" FOREIGN KEY ("hiring_round_id") REFERENCES "public"."hiring_round"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."innovix_competitor"
    ADD CONSTRAINT "innovix_competitor_innovix_master_id_fkey" FOREIGN KEY ("innovix_master_id") REFERENCES "public"."innovix_master"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."innovix_master"
    ADD CONSTRAINT "innovix_master_company_id_fkey" FOREIGN KEY ("company_id") REFERENCES "public"."companies"("company_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."innovix_pillar"
    ADD CONSTRAINT "innovix_pillar_innovix_master_id_fkey" FOREIGN KEY ("innovix_master_id") REFERENCES "public"."innovix_master"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."innovix_project"
    ADD CONSTRAINT "innovix_project_innovix_master_id_fkey" FOREIGN KEY ("innovix_master_id") REFERENCES "public"."innovix_master"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."innovix_roadmap"
    ADD CONSTRAINT "innovix_roadmap_innovix_master_id_fkey" FOREIGN KEY ("innovix_master_id") REFERENCES "public"."innovix_master"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."innovix_trend"
    ADD CONSTRAINT "innovix_trend_innovix_master_id_fkey" FOREIGN KEY ("innovix_master_id") REFERENCES "public"."innovix_master"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."profiles"
    ADD CONSTRAINT "profiles_id_fkey" FOREIGN KEY ("id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."skill_set_topics"
    ADD CONSTRAINT "skill_set_topics_skill_set_id_fkey" FOREIGN KEY ("skill_set_id") REFERENCES "public"."skill_set_master"("skill_set_id") ON DELETE CASCADE;



CREATE POLICY "Architects have global scope visibility" ON "public"."profiles" FOR SELECT USING ((EXISTS ( SELECT 1
   FROM "public"."profiles" "profiles_1"
  WHERE (("profiles_1"."id" = "auth"."uid"()) AND ("profiles_1"."role" = 'admin'::"public"."nexus_role")))));



CREATE POLICY "Nodes can update their own telemetry" ON "public"."profiles" FOR UPDATE USING (("auth"."uid"() = "id"));



CREATE POLICY "Nodes can view their own telemetry" ON "public"."profiles" FOR SELECT USING (("auth"."uid"() = "id"));



ALTER TABLE "public"."profiles" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "public_read_company_skill" ON "public"."company_skill" FOR SELECT USING (true);



CREATE POLICY "public_read_hiring_company" ON "public"."hiring_company" FOR SELECT USING (true);



CREATE POLICY "public_read_hiring_job_role" ON "public"."hiring_job_role" FOR SELECT USING (true);



CREATE POLICY "public_read_hiring_round" ON "public"."hiring_round" FOR SELECT USING (true);



CREATE POLICY "public_read_hiring_skill_set" ON "public"."hiring_skill_set" FOR SELECT USING (true);



CREATE POLICY "public_read_innovix_competitor" ON "public"."innovix_competitor" FOR SELECT USING (true);



CREATE POLICY "public_read_innovix_master" ON "public"."innovix_master" FOR SELECT USING (true);





ALTER PUBLICATION "supabase_realtime" OWNER TO "postgres";






GRANT USAGE ON SCHEMA "public" TO "postgres";
GRANT USAGE ON SCHEMA "public" TO "anon";
GRANT USAGE ON SCHEMA "public" TO "authenticated";
GRANT USAGE ON SCHEMA "public" TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_in"("cstring", "oid", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_in"("cstring", "oid", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_in"("cstring", "oid", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_in"("cstring", "oid", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_out"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_out"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_out"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_out"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_recv"("internal", "oid", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_recv"("internal", "oid", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_recv"("internal", "oid", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_recv"("internal", "oid", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_send"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_send"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_send"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_send"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_typmod_in"("cstring"[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_typmod_in"("cstring"[]) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_typmod_in"("cstring"[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_typmod_in"("cstring"[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_in"("cstring", "oid", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_in"("cstring", "oid", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_in"("cstring", "oid", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_in"("cstring", "oid", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_out"("public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_out"("public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_out"("public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_out"("public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_recv"("internal", "oid", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_recv"("internal", "oid", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_recv"("internal", "oid", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_recv"("internal", "oid", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_send"("public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_send"("public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_send"("public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_send"("public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_typmod_in"("cstring"[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_typmod_in"("cstring"[]) TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_typmod_in"("cstring"[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_typmod_in"("cstring"[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_in"("cstring", "oid", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_in"("cstring", "oid", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_in"("cstring", "oid", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_in"("cstring", "oid", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_out"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_out"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_out"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_out"("public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_recv"("internal", "oid", integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_recv"("internal", "oid", integer) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_recv"("internal", "oid", integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_recv"("internal", "oid", integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_send"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_send"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_send"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_send"("public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_typmod_in"("cstring"[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_typmod_in"("cstring"[]) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_typmod_in"("cstring"[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_typmod_in"("cstring"[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_halfvec"(real[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(real[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(real[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(real[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(real[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(real[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(real[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(real[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_vector"(real[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_vector"(real[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_vector"(real[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_vector"(real[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_halfvec"(double precision[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(double precision[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(double precision[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(double precision[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(double precision[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(double precision[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(double precision[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(double precision[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_vector"(double precision[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_vector"(double precision[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_vector"(double precision[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_vector"(double precision[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_halfvec"(integer[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(integer[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(integer[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(integer[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(integer[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(integer[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(integer[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(integer[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_vector"(integer[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_vector"(integer[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_vector"(integer[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_vector"(integer[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_halfvec"(numeric[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(numeric[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(numeric[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_halfvec"(numeric[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(numeric[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(numeric[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(numeric[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_sparsevec"(numeric[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."array_to_vector"(numeric[], integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."array_to_vector"(numeric[], integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."array_to_vector"(numeric[], integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."array_to_vector"(numeric[], integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_to_float4"("public"."halfvec", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_to_float4"("public"."halfvec", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_to_float4"("public"."halfvec", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_to_float4"("public"."halfvec", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec"("public"."halfvec", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec"("public"."halfvec", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec"("public"."halfvec", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec"("public"."halfvec", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_to_sparsevec"("public"."halfvec", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_to_sparsevec"("public"."halfvec", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_to_sparsevec"("public"."halfvec", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_to_sparsevec"("public"."halfvec", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_to_vector"("public"."halfvec", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_to_vector"("public"."halfvec", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_to_vector"("public"."halfvec", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_to_vector"("public"."halfvec", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_to_halfvec"("public"."sparsevec", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_to_halfvec"("public"."sparsevec", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_to_halfvec"("public"."sparsevec", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_to_halfvec"("public"."sparsevec", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec"("public"."sparsevec", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec"("public"."sparsevec", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec"("public"."sparsevec", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec"("public"."sparsevec", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_to_vector"("public"."sparsevec", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_to_vector"("public"."sparsevec", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_to_vector"("public"."sparsevec", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_to_vector"("public"."sparsevec", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_to_float4"("public"."vector", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_to_float4"("public"."vector", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_to_float4"("public"."vector", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_to_float4"("public"."vector", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_to_halfvec"("public"."vector", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_to_halfvec"("public"."vector", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_to_halfvec"("public"."vector", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_to_halfvec"("public"."vector", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_to_sparsevec"("public"."vector", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_to_sparsevec"("public"."vector", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_to_sparsevec"("public"."vector", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_to_sparsevec"("public"."vector", integer, boolean) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector"("public"."vector", integer, boolean) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector"("public"."vector", integer, boolean) TO "anon";
GRANT ALL ON FUNCTION "public"."vector"("public"."vector", integer, boolean) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector"("public"."vector", integer, boolean) TO "service_role";






















































































































































GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."binary_quantize"("public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."cosine_distance"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_or_create_company"("company_name_input" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."get_or_create_company"("company_name_input" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_or_create_company"("company_name_input" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_proficiency_level_id"("prof_code" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."get_proficiency_level_id"("prof_code" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_proficiency_level_id"("prof_code" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."get_skill_set_id"("skill_name" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."get_skill_set_id"("skill_name" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."get_skill_set_id"("skill_name" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_accum"(double precision[], "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_accum"(double precision[], "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_accum"(double precision[], "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_accum"(double precision[], "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_add"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_add"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_add"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_add"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_avg"(double precision[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_avg"(double precision[]) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_avg"(double precision[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_avg"(double precision[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_cmp"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_cmp"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_cmp"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_cmp"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_combine"(double precision[], double precision[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_combine"(double precision[], double precision[]) TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_combine"(double precision[], double precision[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_combine"(double precision[], double precision[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_concat"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_concat"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_concat"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_concat"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_eq"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_eq"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_eq"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_eq"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_ge"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_ge"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_ge"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_ge"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_gt"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_gt"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_gt"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_gt"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_l2_squared_distance"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_l2_squared_distance"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_l2_squared_distance"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_l2_squared_distance"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_le"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_le"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_le"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_le"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_lt"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_lt"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_lt"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_lt"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_mul"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_mul"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_mul"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_mul"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_ne"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_ne"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_ne"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_ne"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_negative_inner_product"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_negative_inner_product"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_negative_inner_product"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_negative_inner_product"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_spherical_distance"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_spherical_distance"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_spherical_distance"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_spherical_distance"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."halfvec_sub"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."halfvec_sub"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."halfvec_sub"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."halfvec_sub"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."hamming_distance"(bit, bit) TO "postgres";
GRANT ALL ON FUNCTION "public"."hamming_distance"(bit, bit) TO "anon";
GRANT ALL ON FUNCTION "public"."hamming_distance"(bit, bit) TO "authenticated";
GRANT ALL ON FUNCTION "public"."hamming_distance"(bit, bit) TO "service_role";



GRANT ALL ON FUNCTION "public"."hnsw_bit_support"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."hnsw_bit_support"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."hnsw_bit_support"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."hnsw_bit_support"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."hnsw_halfvec_support"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."hnsw_halfvec_support"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."hnsw_halfvec_support"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."hnsw_halfvec_support"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."hnsw_sparsevec_support"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."hnsw_sparsevec_support"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."hnsw_sparsevec_support"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."hnsw_sparsevec_support"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."hnswhandler"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."hnswhandler"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."hnswhandler"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."hnswhandler"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."inner_product"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."inner_product"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."inner_product"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."inner_product"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."ivfflat_bit_support"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."ivfflat_bit_support"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."ivfflat_bit_support"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."ivfflat_bit_support"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."ivfflat_halfvec_support"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."ivfflat_halfvec_support"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."ivfflat_halfvec_support"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."ivfflat_halfvec_support"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."ivfflathandler"("internal") TO "postgres";
GRANT ALL ON FUNCTION "public"."ivfflathandler"("internal") TO "anon";
GRANT ALL ON FUNCTION "public"."ivfflathandler"("internal") TO "authenticated";
GRANT ALL ON FUNCTION "public"."ivfflathandler"("internal") TO "service_role";



GRANT ALL ON FUNCTION "public"."jaccard_distance"(bit, bit) TO "postgres";
GRANT ALL ON FUNCTION "public"."jaccard_distance"(bit, bit) TO "anon";
GRANT ALL ON FUNCTION "public"."jaccard_distance"(bit, bit) TO "authenticated";
GRANT ALL ON FUNCTION "public"."jaccard_distance"(bit, bit) TO "service_role";



GRANT ALL ON FUNCTION "public"."l1_distance"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l1_distance"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l1_distance"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l1_distance"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_distance"("public"."halfvec", "public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."halfvec", "public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."halfvec", "public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."halfvec", "public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_distance"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_distance"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_distance"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_norm"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_norm"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_norm"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_norm"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_norm"("public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_norm"("public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_norm"("public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_norm"("public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."l2_normalize"("public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."match_companies"("query_embedding" "public"."vector", "match_threshold" double precision, "match_count" integer) TO "anon";
GRANT ALL ON FUNCTION "public"."match_companies"("query_embedding" "public"."vector", "match_threshold" double precision, "match_count" integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."match_companies"("query_embedding" "public"."vector", "match_threshold" double precision, "match_count" integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."parse_level_number"("level_text" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."parse_level_number"("level_text" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."parse_level_number"("level_text" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."parse_skill_value"("skill_value" "text") TO "anon";
GRANT ALL ON FUNCTION "public"."parse_skill_value"("skill_value" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."parse_skill_value"("skill_value" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."process_staging_company_skill_levels"() TO "anon";
GRANT ALL ON FUNCTION "public"."process_staging_company_skill_levels"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."process_staging_company_skill_levels"() TO "service_role";



GRANT ALL ON FUNCTION "public"."process_staging_skill_topics"() TO "anon";
GRANT ALL ON FUNCTION "public"."process_staging_skill_topics"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."process_staging_skill_topics"() TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_cmp"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_cmp"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_cmp"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_cmp"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_eq"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_eq"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_eq"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_eq"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_ge"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_ge"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_ge"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_ge"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_gt"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_gt"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_gt"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_gt"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_l2_squared_distance"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_l2_squared_distance"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_l2_squared_distance"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_l2_squared_distance"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_le"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_le"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_le"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_le"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_lt"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_lt"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_lt"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_lt"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_ne"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_ne"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_ne"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_ne"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sparsevec_negative_inner_product"("public"."sparsevec", "public"."sparsevec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sparsevec_negative_inner_product"("public"."sparsevec", "public"."sparsevec") TO "anon";
GRANT ALL ON FUNCTION "public"."sparsevec_negative_inner_product"("public"."sparsevec", "public"."sparsevec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sparsevec_negative_inner_product"("public"."sparsevec", "public"."sparsevec") TO "service_role";



GRANT ALL ON FUNCTION "public"."subvector"("public"."halfvec", integer, integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."subvector"("public"."halfvec", integer, integer) TO "anon";
GRANT ALL ON FUNCTION "public"."subvector"("public"."halfvec", integer, integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."subvector"("public"."halfvec", integer, integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."subvector"("public"."vector", integer, integer) TO "postgres";
GRANT ALL ON FUNCTION "public"."subvector"("public"."vector", integer, integer) TO "anon";
GRANT ALL ON FUNCTION "public"."subvector"("public"."vector", integer, integer) TO "authenticated";
GRANT ALL ON FUNCTION "public"."subvector"("public"."vector", integer, integer) TO "service_role";



GRANT ALL ON FUNCTION "public"."update_modified_column"() TO "anon";
GRANT ALL ON FUNCTION "public"."update_modified_column"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."update_modified_column"() TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_accum"(double precision[], "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_accum"(double precision[], "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_accum"(double precision[], "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_accum"(double precision[], "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_add"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_add"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_add"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_add"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_avg"(double precision[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_avg"(double precision[]) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_avg"(double precision[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_avg"(double precision[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_cmp"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_cmp"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_cmp"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_cmp"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_combine"(double precision[], double precision[]) TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_combine"(double precision[], double precision[]) TO "anon";
GRANT ALL ON FUNCTION "public"."vector_combine"(double precision[], double precision[]) TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_combine"(double precision[], double precision[]) TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_concat"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_concat"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_concat"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_concat"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_dims"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_dims"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_dims"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_dims"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_dims"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_dims"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_dims"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_dims"("public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_eq"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_eq"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_eq"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_eq"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_ge"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_ge"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_ge"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_ge"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_gt"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_gt"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_gt"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_gt"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_l2_squared_distance"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_l2_squared_distance"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_l2_squared_distance"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_l2_squared_distance"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_le"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_le"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_le"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_le"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_lt"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_lt"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_lt"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_lt"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_mul"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_mul"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_mul"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_mul"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_ne"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_ne"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_ne"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_ne"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_negative_inner_product"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_negative_inner_product"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_negative_inner_product"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_negative_inner_product"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_norm"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_norm"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_norm"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_norm"("public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_spherical_distance"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_spherical_distance"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_spherical_distance"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_spherical_distance"("public"."vector", "public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."vector_sub"("public"."vector", "public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."vector_sub"("public"."vector", "public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."vector_sub"("public"."vector", "public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."vector_sub"("public"."vector", "public"."vector") TO "service_role";












GRANT ALL ON FUNCTION "public"."avg"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."avg"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."avg"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."avg"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."avg"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."avg"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."avg"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."avg"("public"."vector") TO "service_role";



GRANT ALL ON FUNCTION "public"."sum"("public"."halfvec") TO "postgres";
GRANT ALL ON FUNCTION "public"."sum"("public"."halfvec") TO "anon";
GRANT ALL ON FUNCTION "public"."sum"("public"."halfvec") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sum"("public"."halfvec") TO "service_role";



GRANT ALL ON FUNCTION "public"."sum"("public"."vector") TO "postgres";
GRANT ALL ON FUNCTION "public"."sum"("public"."vector") TO "anon";
GRANT ALL ON FUNCTION "public"."sum"("public"."vector") TO "authenticated";
GRANT ALL ON FUNCTION "public"."sum"("public"."vector") TO "service_role";









GRANT ALL ON TABLE "public"."companies" TO "anon";
GRANT ALL ON TABLE "public"."companies" TO "authenticated";
GRANT ALL ON TABLE "public"."companies" TO "service_role";



GRANT ALL ON SEQUENCE "public"."companies_company_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."companies_company_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."companies_company_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."company_brand_reputation" TO "anon";
GRANT ALL ON TABLE "public"."company_brand_reputation" TO "authenticated";
GRANT ALL ON TABLE "public"."company_brand_reputation" TO "service_role";



GRANT ALL ON TABLE "public"."company_business" TO "anon";
GRANT ALL ON TABLE "public"."company_business" TO "authenticated";
GRANT ALL ON TABLE "public"."company_business" TO "service_role";



GRANT ALL ON TABLE "public"."company_compensation" TO "anon";
GRANT ALL ON TABLE "public"."company_compensation" TO "authenticated";
GRANT ALL ON TABLE "public"."company_compensation" TO "service_role";



GRANT ALL ON TABLE "public"."company_culture" TO "anon";
GRANT ALL ON TABLE "public"."company_culture" TO "authenticated";
GRANT ALL ON TABLE "public"."company_culture" TO "service_role";



GRANT ALL ON TABLE "public"."company_financials" TO "anon";
GRANT ALL ON TABLE "public"."company_financials" TO "authenticated";
GRANT ALL ON TABLE "public"."company_financials" TO "service_role";



GRANT ALL ON TABLE "public"."company_logistics" TO "anon";
GRANT ALL ON TABLE "public"."company_logistics" TO "authenticated";
GRANT ALL ON TABLE "public"."company_logistics" TO "service_role";



GRANT ALL ON TABLE "public"."company_people" TO "anon";
GRANT ALL ON TABLE "public"."company_people" TO "authenticated";
GRANT ALL ON TABLE "public"."company_people" TO "service_role";



GRANT ALL ON TABLE "public"."company_skill" TO "anon";
GRANT ALL ON TABLE "public"."company_skill" TO "authenticated";
GRANT ALL ON TABLE "public"."company_skill" TO "service_role";



GRANT ALL ON SEQUENCE "public"."company_skill_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."company_skill_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."company_skill_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."company_skill_levels" TO "anon";
GRANT ALL ON TABLE "public"."company_skill_levels" TO "authenticated";
GRANT ALL ON TABLE "public"."company_skill_levels" TO "service_role";



GRANT ALL ON SEQUENCE "public"."company_skill_levels_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."company_skill_levels_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."company_skill_levels_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."company_talent_growth" TO "anon";
GRANT ALL ON TABLE "public"."company_talent_growth" TO "authenticated";
GRANT ALL ON TABLE "public"."company_talent_growth" TO "service_role";



GRANT ALL ON TABLE "public"."company_technologies" TO "anon";
GRANT ALL ON TABLE "public"."company_technologies" TO "authenticated";
GRANT ALL ON TABLE "public"."company_technologies" TO "service_role";



GRANT ALL ON TABLE "public"."hiring_company" TO "anon";
GRANT ALL ON TABLE "public"."hiring_company" TO "authenticated";
GRANT ALL ON TABLE "public"."hiring_company" TO "service_role";



GRANT ALL ON SEQUENCE "public"."hiring_company_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."hiring_company_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."hiring_company_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."hiring_job_role" TO "anon";
GRANT ALL ON TABLE "public"."hiring_job_role" TO "authenticated";
GRANT ALL ON TABLE "public"."hiring_job_role" TO "service_role";



GRANT ALL ON SEQUENCE "public"."hiring_job_role_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."hiring_job_role_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."hiring_job_role_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."hiring_round" TO "anon";
GRANT ALL ON TABLE "public"."hiring_round" TO "authenticated";
GRANT ALL ON TABLE "public"."hiring_round" TO "service_role";



GRANT ALL ON SEQUENCE "public"."hiring_round_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."hiring_round_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."hiring_round_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."hiring_skill_set" TO "anon";
GRANT ALL ON TABLE "public"."hiring_skill_set" TO "authenticated";
GRANT ALL ON TABLE "public"."hiring_skill_set" TO "service_role";



GRANT ALL ON SEQUENCE "public"."hiring_skill_set_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."hiring_skill_set_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."hiring_skill_set_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."innovix_competitor" TO "anon";
GRANT ALL ON TABLE "public"."innovix_competitor" TO "authenticated";
GRANT ALL ON TABLE "public"."innovix_competitor" TO "service_role";



GRANT ALL ON SEQUENCE "public"."innovix_competitor_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."innovix_competitor_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."innovix_competitor_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."innovix_master" TO "anon";
GRANT ALL ON TABLE "public"."innovix_master" TO "authenticated";
GRANT ALL ON TABLE "public"."innovix_master" TO "service_role";



GRANT ALL ON SEQUENCE "public"."innovix_master_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."innovix_master_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."innovix_master_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."innovix_pillar" TO "anon";
GRANT ALL ON TABLE "public"."innovix_pillar" TO "authenticated";
GRANT ALL ON TABLE "public"."innovix_pillar" TO "service_role";



GRANT ALL ON SEQUENCE "public"."innovix_pillar_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."innovix_pillar_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."innovix_pillar_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."innovix_project" TO "anon";
GRANT ALL ON TABLE "public"."innovix_project" TO "authenticated";
GRANT ALL ON TABLE "public"."innovix_project" TO "service_role";



GRANT ALL ON SEQUENCE "public"."innovix_project_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."innovix_project_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."innovix_project_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."innovix_roadmap" TO "anon";
GRANT ALL ON TABLE "public"."innovix_roadmap" TO "authenticated";
GRANT ALL ON TABLE "public"."innovix_roadmap" TO "service_role";



GRANT ALL ON SEQUENCE "public"."innovix_roadmap_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."innovix_roadmap_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."innovix_roadmap_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."innovix_trend" TO "anon";
GRANT ALL ON TABLE "public"."innovix_trend" TO "authenticated";
GRANT ALL ON TABLE "public"."innovix_trend" TO "service_role";



GRANT ALL ON SEQUENCE "public"."innovix_trend_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."innovix_trend_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."innovix_trend_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."proficiency_levels" TO "anon";
GRANT ALL ON TABLE "public"."proficiency_levels" TO "authenticated";
GRANT ALL ON TABLE "public"."proficiency_levels" TO "service_role";



GRANT ALL ON TABLE "public"."profiles" TO "anon";
GRANT ALL ON TABLE "public"."profiles" TO "authenticated";
GRANT ALL ON TABLE "public"."profiles" TO "service_role";



GRANT ALL ON TABLE "public"."skill_set_master" TO "anon";
GRANT ALL ON TABLE "public"."skill_set_master" TO "authenticated";
GRANT ALL ON TABLE "public"."skill_set_master" TO "service_role";



GRANT ALL ON SEQUENCE "public"."skill_set_master_skill_set_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."skill_set_master_skill_set_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."skill_set_master_skill_set_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."skill_set_topics" TO "anon";
GRANT ALL ON TABLE "public"."skill_set_topics" TO "authenticated";
GRANT ALL ON TABLE "public"."skill_set_topics" TO "service_role";



GRANT ALL ON SEQUENCE "public"."skill_set_topics_topic_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."skill_set_topics_topic_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."skill_set_topics_topic_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."staging_company_skill_levels" TO "anon";
GRANT ALL ON TABLE "public"."staging_company_skill_levels" TO "authenticated";
GRANT ALL ON TABLE "public"."staging_company_skill_levels" TO "service_role";



GRANT ALL ON SEQUENCE "public"."staging_company_skill_levels_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."staging_company_skill_levels_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."staging_company_skill_levels_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."staging_skill_topics" TO "anon";
GRANT ALL ON TABLE "public"."staging_skill_topics" TO "authenticated";
GRANT ALL ON TABLE "public"."staging_skill_topics" TO "service_role";



GRANT ALL ON SEQUENCE "public"."staging_skill_topics_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."staging_skill_topics_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."staging_skill_topics_id_seq" TO "service_role";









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































