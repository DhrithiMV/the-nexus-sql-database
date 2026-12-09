# The Nexus — College Placement ERP Database Schema

Relational PostgreSQL and Supabase database architecture powering **The Nexus**, a working college placement ERP platform with Role-Based Access Control (RBAC). Built through the **8-stage RADIX program**, the system transforms 163 defined company parameters into a normalized 100+ table schema populated with ~100 recruiting companies to support structured querying and Exploratory Data Analysis (EDA).

---

## Database Architecture & Highlights

* **100+ Table Relational Normalization:** Decomposed **163 company parameters** into a normalized PostgreSQL schema to eliminate data redundancy, enforce referential integrity via primary/foreign key constraints, and prevent update anomalies.
* **Role-Based Access Control (RBAC):** Designed permission boundaries and Supabase Row-Level Security (RLS) rules to isolate data access across student, placement coordinator, and administrative roles.
* **Structured Data for EDA & Reporting:** Populated with structured records for **~100 companies**, enabling reliable SQL aggregations, multi-table joins, and Exploratory Data Analysis across hiring criteria, compensation, and recruitment workflows.
* **Production-Grade SQL Definitions:** Includes complete DDL statements (`CREATE TABLE`, constraints, indexes, functions, and security policies) exported directly from Supabase PostgreSQL.

---

## Engineering Lifecycle (8-Stage RADIX Program)

This database forms the core persistence layer developed across the eight stages of the RADIX engineering workflow:

1. **Parameter Discovery:** Identified and standardized 163 distinct company and placement attributes.
2. **Database Normalization:** Modeled entity relationships and decomposed attributes into 100+ normalized PostgreSQL tables.
3. **Test Automation:** Validated schema constraints, data integrity, and query behavior.
4. **Agentic Research:** Gathered and structured recruitment data across ~100 companies.
5. **Agent Orchestration:** Coordinated automated data ingestion and validation pipelines into the relational schema.
6. **DevOps:** Managed schema migrations, environment configuration, and deployment workflows.
7. **Vector Databases:** Paired relational storage with vector indexing for semantic retrieval capabilities.
8. **Enterprise System Architecture:** Integrated the database into a full-stack placement ERP with RBAC governance.
---

## Repository Structure

```text
├── schema.sql      # Full PostgreSQL DDL dump (100+ tables, keys, constraints, indexes, RLS policies)
└── README.md       # System architecture and schema documentation
