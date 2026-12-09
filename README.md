# The Nexus: College Placement ERP Database Schema

Relational PostgreSQL / Supabase database schema for **The Nexus**, a college placement ERP with Role-Based Access Control (RBAC). Built during the **8-stage RADIX program** at Talencia Global, it organises **163 defined company parameters** into a normalized schema of **100+ tables**, giving the ERP structured, queryable company data.

> This repository contains the **database layer only** (the schema). The ERP's application code, test suite and the populated data are not included here.

## Highlights

- **100+ table normalized schema:** 163 company parameters decomposed into related tables to reduce redundancy, enforce referential integrity with primary and foreign key constraints, and avoid update anomalies.
- **Role-based access control:** Permission boundaries for student, placement coordinator and administrator roles.
- **Built for analysis:** The ERP database was populated with about 100 recruiting companies, supporting SQL aggregations, multi-table joins and Exploratory Data Analysis (EDA) across hiring criteria, compensation and recruitment workflows.
- **Complete SQL definitions:** `schema.sql` holds the full DDL (tables, constraints, indexes, functions and security policies) exported from Supabase PostgreSQL.

## Tech Stack

PostgreSQL, Supabase, SQL

## Where This Fits in the RADIX Program

The schema is the persistence layer of a larger project built across eight stages:

| # | Stage | Contribution to the project |
|---|-------|-----------------------------|
| 1 | Parameter Discovery | Identified and standardised 163 company and placement attributes |
| 2 | Database Normalization | Modeled entity relationships and decomposed the attributes into 100+ PostgreSQL tables (**the output in this repo**) |
| 3 | Test Automation | Metadata-driven Pytest checks to validate schema constraints and catch data anomalies |
| 4 | Agentic Research | Collected and structured recruitment data for about 100 companies |
| 5 | Agent Orchestration | Multi-agent workflows to automate data collection and validation |
| 6 | DevOps | Containerized services with Docker and Jenkins CI/CD |
| 7 | Vector Databases | Embeddings and a vector database for semantic search and similarity analysis |
| 8 | Enterprise System Architecture | Integrated the database into the full placement ERP with RBAC |

## Repository Structure

```text
.
├── schema.sql    # Full PostgreSQL DDL (tables, keys, constraints, indexes, functions, RLS policies)
└── README.md     # Schema documentation
```

## Getting Started

**Option 1: Supabase.** Create a new project, open the **SQL Editor**, paste the contents of `schema.sql` and run it.

**Option 2: PostgreSQL command line.**

```bash
createdb nexus
psql -d nexus -f schema.sql
```

If the file contains Supabase-specific policies (for example ones that reference the `auth` schema), run it on a Supabase project rather than plain PostgreSQL.

## Acknowledgements

Built as part of the RADIX Program by Talencia Global.
