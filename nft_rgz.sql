-- PostgreSQL 18, pgcrypto, shared_preload_libraries = 'pgaudit'
-- psql -X -U postgres -d postgres -f nft_rgz.sql
\set ON_ERROR_STOP on
\encoding UTF8
SELECT 'CREATE DATABASE nft_rgz' WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'nft_rgz') \gexec
\connect nft_rgz

BEGIN;
DO $$ BEGIN
 IF current_database()<>'nft_rgz' THEN RAISE EXCEPTION 'Use nft_rgz'; END IF;
END $$;
CREATE ROLE lab_alice LOGIN NOINHERIT NOBYPASSRLS;
CREATE ROLE lab_bob LOGIN NOINHERIT NOBYPASSRLS;
CREATE ROLE lab_reader LOGIN NOINHERIT NOBYPASSRLS;
CREATE ROLE lab_dml LOGIN NOINHERIT NOBYPASSRLS;
CREATE ROLE lab_security LOGIN NOINHERIT NOBYPASSRLS;
CREATE ROLE lab_ddl LOGIN NOINHERIT NOBYPASSRLS;
CREATE ROLE lab_auditor LOGIN NOINHERIT NOBYPASSRLS;

CREATE ROLE app_owner NOLOGIN NOINHERIT;
CREATE ROLE app_reader NOLOGIN NOINHERIT;
CREATE ROLE app_writer NOLOGIN NOINHERIT;
CREATE ROLE auditor NOLOGIN NOINHERIT;
CREATE ROLE ddl_admin NOLOGIN NOINHERIT;
CREATE ROLE dml_admin NOLOGIN NOINHERIT;
CREATE ROLE security_admin NOLOGIN NOINHERIT;
CREATE ROLE audit_owner NOLOGIN NOINHERIT;

REVOKE ALL ON DATABASE nft_rgz FROM PUBLIC;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
CREATE SCHEMA app AUTHORIZATION app_owner;
CREATE SCHEMA ref AUTHORIZATION app_owner;
CREATE SCHEMA audit AUTHORIZATION audit_owner;
CREATE SCHEMA stg AUTHORIZATION audit_owner;
COMMENT ON SCHEMA app IS 'Бизнес-данные NFT-маркетплейса';
COMMENT ON SCHEMA ref IS 'Справочники сетей и игр';
COMMENT ON SCHEMA audit IS 'Журналы; чтение только auditor, запись через триггеры';
COMMENT ON SCHEMA stg IS 'Служебная регистрация начала сессии';
CREATE EXTENSION pgcrypto WITH SCHEMA ref;
CREATE EXTENSION pgaudit WITH SCHEMA audit;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner REVOKE ALL ON TABLES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner REVOKE ALL ON SEQUENCES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner REVOKE USAGE ON TYPES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE audit_owner REVOKE ALL ON TABLES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE audit_owner REVOKE ALL ON SEQUENCES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE audit_owner REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE audit_owner REVOKE USAGE ON TYPES FROM PUBLIC;

ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES REVOKE ALL ON TABLES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES REVOKE ALL ON SEQUENCES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES REVOKE USAGE ON TYPES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE audit_owner IN SCHEMA audit
  GRANT SELECT ON TABLES TO auditor;
SET ROLE app_owner;
CREATE TABLE ref.blockchain (
 chain_id integer PRIMARY KEY CHECK (chain_id > 0),
 chain_name text NOT NULL UNIQUE CHECK (length(chain_name) BETWEEN 1 AND 80),
 native_symbol varchar(12) NOT NULL CHECK (native_symbol ~ '^[A-Z0-9]{2,12}$')
);
CREATE TABLE ref.game (
 game_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 game_name text NOT NULL UNIQUE CHECK (length(game_name) BETWEEN 1 AND 100),
 publisher text NOT NULL CHECK (length(publisher) > 0)
);
CREATE TABLE app.user_account (
 user_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 db_principal name NOT NULL UNIQUE,
 display_name varchar(80) NOT NULL UNIQUE,
 email text NOT NULL UNIQUE CHECK (email ~ '^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$'),
 enabled boolean NOT NULL DEFAULT true,
 created_at timestamptz NOT NULL DEFAULT current_timestamp
);
CREATE TABLE app.wallet (
 wallet_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 user_id bigint NOT NULL REFERENCES app.user_account(user_id),
 chain_id integer NOT NULL REFERENCES ref.blockchain(chain_id),
 address varchar(42) NOT NULL CHECK (address ~ '^0x[0-9a-f]{40}$'),
 verified_at timestamptz NOT NULL,
 UNIQUE (chain_id,address), UNIQUE (wallet_id,chain_id)
);
CREATE INDEX wallet_user_idx ON app.wallet(user_id);
CREATE TABLE app.collection (
 collection_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 chain_id integer NOT NULL REFERENCES ref.blockchain(chain_id),
 contract_address varchar(42) NOT NULL CHECK (contract_address ~ '^0x[0-9a-f]{40}$'),
 creator_wallet_id bigint NOT NULL,
 collection_name text NOT NULL CHECK (length(collection_name) BETWEEN 1 AND 100),
 FOREIGN KEY (creator_wallet_id,chain_id) REFERENCES app.wallet(wallet_id,chain_id),
 UNIQUE (chain_id,contract_address), UNIQUE (collection_id,chain_id)
);
CREATE INDEX collection_creator_idx ON app.collection(creator_wallet_id,chain_id);
CREATE TABLE app.nft_asset (
 asset_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 collection_id bigint NOT NULL,
 chain_id integer NOT NULL,
 token_id numeric(78,0) NOT NULL CHECK (token_id >= 0 AND token_id < power(2::numeric,256)),
 owner_wallet_id bigint NOT NULL,
 metadata_uri text NOT NULL CHECK (metadata_uri ~ '^(ipfs://|https://)'),
 metadata jsonb NOT NULL CHECK (jsonb_typeof(metadata) = 'object'),
 metadata_sha256 bytea NOT NULL CHECK (octet_length(metadata_sha256) = 32),
 FOREIGN KEY (collection_id,chain_id) REFERENCES app.collection(collection_id,chain_id),
 FOREIGN KEY (owner_wallet_id,chain_id) REFERENCES app.wallet(wallet_id,chain_id),
 UNIQUE (collection_id,token_id), UNIQUE (asset_id,chain_id),
 CHECK (metadata_sha256 = ref.digest(metadata::text,'sha256'))
);
CREATE INDEX nft_owner_idx ON app.nft_asset(owner_wallet_id,chain_id);
CREATE TABLE app.game_asset (
 game_id bigint NOT NULL REFERENCES ref.game(game_id),
 asset_id bigint NOT NULL REFERENCES app.nft_asset(asset_id),
 item_type varchar(40) NOT NULL CHECK (length(item_type) > 0),
 PRIMARY KEY (game_id,asset_id)
);
CREATE INDEX game_asset_asset_idx ON app.game_asset(asset_id);
CREATE TABLE app.listing (
 listing_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 asset_id bigint NOT NULL,
 chain_id integer NOT NULL,
 seller_wallet_id bigint NOT NULL,
 price numeric(36,18) NOT NULL CHECK (price > 0),
 status varchar(12) NOT NULL DEFAULT 'open' CHECK (status IN ('open','cancelled')),
 created_at timestamptz NOT NULL DEFAULT current_timestamp,
 FOREIGN KEY (asset_id,chain_id) REFERENCES app.nft_asset(asset_id,chain_id),
 FOREIGN KEY (seller_wallet_id,chain_id) REFERENCES app.wallet(wallet_id,chain_id)
);
CREATE UNIQUE INDEX listing_one_open_idx ON app.listing(asset_id) WHERE status='open';
CREATE INDEX listing_seller_idx ON app.listing(seller_wallet_id,chain_id);
CREATE INDEX listing_asset_idx ON app.listing(asset_id,chain_id);
CREATE TABLE app.asset_transfer (
 transfer_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 asset_id bigint NOT NULL,
 chain_id integer NOT NULL,
 from_wallet_id bigint NOT NULL,
 to_wallet_id bigint NOT NULL,
 tx_hash varchar(66) NOT NULL CHECK (tx_hash ~ '^0x[0-9a-f]{64}$'),
 log_index integer NOT NULL CHECK (log_index >= 0),
 block_number bigint NOT NULL CHECK (block_number > 0),
 transferred_at timestamptz NOT NULL,
 FOREIGN KEY (asset_id,chain_id) REFERENCES app.nft_asset(asset_id,chain_id),
 FOREIGN KEY (from_wallet_id,chain_id) REFERENCES app.wallet(wallet_id,chain_id),
 FOREIGN KEY (to_wallet_id,chain_id) REFERENCES app.wallet(wallet_id,chain_id),
 CHECK (from_wallet_id <> to_wallet_id),
 UNIQUE (chain_id,tx_hash,log_index)
);
CREATE INDEX transfer_asset_idx ON app.asset_transfer(asset_id,chain_id);
CREATE INDEX transfer_from_idx ON app.asset_transfer(from_wallet_id,chain_id);
CREATE INDEX transfer_to_idx ON app.asset_transfer(to_wallet_id,chain_id);
RESET ROLE;
GRANT app_writer TO lab_alice,lab_bob;
GRANT app_reader TO lab_reader;
GRANT auditor TO lab_auditor;
GRANT dml_admin TO lab_dml;
GRANT security_admin TO lab_security;
GRANT ddl_admin TO lab_ddl;
GRANT CONNECT ON DATABASE nft_rgz TO lab_alice,lab_bob,lab_reader,lab_dml,lab_security,lab_ddl,lab_auditor;
ALTER DATABASE nft_rgz SET pgaudit.log='read,write,ddl,role';
ALTER DATABASE nft_rgz SET pgaudit.log_statement=off;
ALTER DATABASE nft_rgz SET pgaudit.log_parameter=off;
ALTER DATABASE nft_rgz SET pgaudit.log_relation=on;
ALTER DATABASE nft_rgz SET log_min_error_statement='panic';
ALTER DATABASE nft_rgz SET log_parameter_max_length_on_error=0;


INSERT INTO ref.blockchain(chain_id,chain_name,native_symbol)
VALUES
 (1,'Ethereum','ETH'),
 (137,'Polygon','POL');

INSERT INTO ref.game(game_id,game_name,publisher) OVERRIDING SYSTEM VALUE
VALUES
 (1,'Counter-Strike 2','Valve'),
 (2,'Dota 2','Valve'),
 (3,'Portal 2','Valve'),
 (4,'Team Fortress 2','Valve'),
 (5,'Half-Life 2','Valve'),
 (6,'The Witcher 3: Wild Hunt','CD PROJEKT RED'),
 (7,'Cyberpunk 2077','CD PROJEKT RED'),
 (8,'Stardew Valley','ConcernedApe'),
 (9,'Terraria','Re-Logic'),
 (10,'Hades','Supergiant Games');

SELECT setval(pg_get_serial_sequence('ref.game','game_id'),(SELECT max(game_id) FROM ref.game),true);

INSERT INTO app.user_account(user_id,db_principal,display_name,email,enabled,created_at) OVERRIDING SYSTEM VALUE
VALUES
 (1,'lab_alice','alice_frost','alina.morozova@example.com',true,'2026-02-04T10:07:00+07:00'),
 (2,'lab_bob','boris_wolf','boris.volkov@example.com',true,'2026-02-05T11:14:00+07:00'),
 (3,'demo_user_3','neva_pixel','maria.nechaeva@example.com',true,'2026-02-06T12:21:00+07:00'),
 (4,'demo_user_4','siberian_fox','nikita.sokolov@example.com',true,'2026-02-07T13:28:00+07:00'),
 (5,'demo_user_5','quiet_raven','daria.orlova@example.com',true,'2026-02-08T14:35:00+07:00'),
 (6,'demo_user_6','silver_roach','artem.belov@example.com',true,'2026-02-09T15:42:00+07:00'),
 (7,'demo_user_7','neon_kira','kira.lavrova@example.com',true,'2026-02-10T16:49:00+07:00'),
 (8,'demo_user_8','mint_farmer','elena.zaitseva@example.com',true,'2026-02-11T17:56:00+07:00'),
 (9,'demo_user_9','copper_owl','pavel.medvedev@example.com',true,'2026-02-12T09:03:00+07:00'),
 (10,'demo_user_10','ember_runner','roman.kuznetsov@example.com',true,'2026-02-13T10:10:00+07:00');

SELECT setval(pg_get_serial_sequence('app.user_account','user_id'),(SELECT max(user_id) FROM app.user_account),true);

INSERT INTO app.wallet(wallet_id,user_id,chain_id,address,verified_at) OVERRIDING SYSTEM VALUE
VALUES
 (1,1,1,'0xcab62dce834df12f88efc61be4f27e3986e1fb7e','2026-03-03T11:11:00+07:00'),
 (2,2,1,'0x080b77d52b8748dfb2fd88510fc37e0b661e6492','2026-03-04T12:22:00+07:00'),
 (3,3,1,'0xd23e29b40d931ecf2aaeba40a4432def23235432','2026-03-05T13:33:00+07:00'),
 (4,4,1,'0x3108892f7b632791265d41dfe70478ab99e78b11','2026-03-06T14:44:00+07:00'),
 (5,5,1,'0x6c94477dfec4050f64b4cf67ab96fe589ccffb0e','2026-03-07T15:55:00+07:00'),
 (6,6,1,'0x4a53d2769213ed94bb8b189b95ad016b37c680fd','2026-03-08T16:06:00+07:00'),
 (7,7,1,'0x25aa41396aa941df0d33796469ace9a4eb3a0c40','2026-03-09T17:17:00+07:00'),
 (8,8,1,'0xe395438d59c2fd920c9995d993179fa663154772','2026-03-10T10:28:00+07:00'),
 (9,9,1,'0xa1a23af0a20aa469a40b0b7b939f42f034bb41d4','2026-03-11T11:39:00+07:00'),
 (10,10,1,'0x76b8bce4407dfae5bea237b6351802c213106ab4','2026-03-12T12:50:00+07:00');

SELECT setval(pg_get_serial_sequence('app.wallet','wallet_id'),(SELECT max(wallet_id) FROM app.wallet),true);

INSERT INTO app.collection(collection_id,chain_id,contract_address,creator_wallet_id,collection_name) OVERRIDING SYSTEM VALUE
VALUES
 (1,1,'0x8923378b8bc2a324deaf19de9acd80211f086d1d',1,'Арена: первый сезон'),
 (2,1,'0x376999465e5d25d7e87705752a03f0ea55ab0945',2,'Легенды Древних'),
 (3,1,'0xb2dbfc8e55b8148893e61d0a5c6aa3424ffe3bd3',3,'Испытания лаборатории'),
 (4,1,'0xaaed0ef2e971e809c5f85f33c41cf1aa613f4c37',4,'Мастерская наёмника'),
 (5,1,'0xd9e08a6486aea3aba4a11da26b7c6b03a600943b',5,'Хроники Сити-17'),
 (6,1,'0x4e1667fe0563885598532b9ac60cf4bafc146894',6,'Тропы Белого Волка'),
 (7,1,'0xfab83c9618ff9ca6446754352ca7a979cf1f3255',7,'Неоновые кварталы'),
 (8,1,'0x97b9cfbfa13b54474189db5923696702cdc5cd9a',8,'Уютная долина'),
 (9,1,'0x2148c0e4d98e66260fa78691700d34f4e15fa7f5',9,'Сокровища подземелий'),
 (10,1,'0x2397eed5647672d39f074b3e3148f41ebd779de1',10,'Дары подземного мира');

SELECT setval(pg_get_serial_sequence('app.collection','collection_id'),(SELECT max(collection_id) FROM app.collection),true);

INSERT INTO app.nft_asset(asset_id,collection_id,chain_id,token_id,owner_wallet_id,metadata_uri,metadata,metadata_sha256) OVERRIDING SYSTEM VALUE
VALUES
 (1,1,1,1017,1,'https://assets.example.com/collections/1/items/1017.json','{"name": "Значок «Северная команда»", "description": "Памятный значок участника осеннего командного турнира.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Редкий"}, {"trait_type": "Коллекция", "value": "Арена: первый сезон"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb,ref.digest(('{"name": "Значок «Северная команда»", "description": "Памятный значок участника осеннего командного турнира.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Редкий"}, {"trait_type": "Коллекция", "value": "Арена: первый сезон"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb)::text,'sha256')),
 (2,2,1,1034,2,'https://assets.example.com/collections/2/items/1034.json','{"name": "Эмблема «Рассвет победителей»", "description": "Коллекционная эмблема за серию командных побед.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Эпический"}, {"trait_type": "Коллекция", "value": "Легенды Древних"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb,ref.digest(('{"name": "Эмблема «Рассвет победителей»", "description": "Коллекционная эмблема за серию командных побед.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Эпический"}, {"trait_type": "Коллекция", "value": "Легенды Древних"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb)::text,'sha256')),
 (3,3,1,1051,3,'https://assets.example.com/collections/3/items/1051.json','{"name": "Куб «Верный напарник»", "description": "Цифровая фигурка куба с мягкой розовой подсветкой.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Редкий"}, {"trait_type": "Коллекция", "value": "Испытания лаборатории"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb,ref.digest(('{"name": "Куб «Верный напарник»", "description": "Цифровая фигурка куба с мягкой розовой подсветкой.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Редкий"}, {"trait_type": "Коллекция", "value": "Испытания лаборатории"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb)::text,'sha256')),
 (4,4,1,1068,4,'https://assets.example.com/collections/4/items/1068.json','{"name": "Шлем «Полевой механик»", "description": "Декоративный шлем с потёртым металлом и медной эмблемой.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Необычный"}, {"trait_type": "Коллекция", "value": "Мастерская наёмника"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb,ref.digest(('{"name": "Шлем «Полевой механик»", "description": "Декоративный шлем с потёртым металлом и медной эмблемой.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Необычный"}, {"trait_type": "Коллекция", "value": "Мастерская наёмника"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb)::text,'sha256')),
 (5,5,1,1085,5,'https://assets.example.com/collections/5/items/1085.json','{"name": "Плакат «Последний поезд»", "description": "Коллекционный городской плакат в приглушённых оранжевых тонах.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Редкий"}, {"trait_type": "Коллекция", "value": "Хроники Сити-17"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb,ref.digest(('{"name": "Плакат «Последний поезд»", "description": "Коллекционный городской плакат в приглушённых оранжевых тонах.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Редкий"}, {"trait_type": "Коллекция", "value": "Хроники Сити-17"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb)::text,'sha256')),
 (6,6,1,1102,6,'https://assets.example.com/collections/6/items/1102.json','{"name": "Медальон «Лунный след»", "description": "Серебристый медальон с гравировкой волка и лунным камнем.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Легендарный"}, {"trait_type": "Коллекция", "value": "Тропы Белого Волка"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb,ref.digest(('{"name": "Медальон «Лунный след»", "description": "Серебристый медальон с гравировкой волка и лунным камнем.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Легендарный"}, {"trait_type": "Коллекция", "value": "Тропы Белого Волка"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb)::text,'sha256')),
 (7,7,1,1119,7,'https://assets.example.com/collections/7/items/1119.json','{"name": "Куртка «Ночной курьер»", "description": "Куртка с бирюзовыми световыми полосами и нашивкой курьера.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Эпический"}, {"trait_type": "Коллекция", "value": "Неоновые кварталы"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb,ref.digest(('{"name": "Куртка «Ночной курьер»", "description": "Куртка с бирюзовыми световыми полосами и нашивкой курьера.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Эпический"}, {"trait_type": "Коллекция", "value": "Неоновые кварталы"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb)::text,'sha256')),
 (8,8,1,1136,8,'https://assets.example.com/collections/8/items/1136.json','{"name": "Фон «Вечер на ферме»", "description": "Пиксельный пейзаж: тёплый свет окон, яблоневый сад и осеннее поле.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Обычный"}, {"trait_type": "Коллекция", "value": "Уютная долина"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb,ref.digest(('{"name": "Фон «Вечер на ферме»", "description": "Пиксельный пейзаж: тёплый свет окон, яблоневый сад и осеннее поле.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Обычный"}, {"trait_type": "Коллекция", "value": "Уютная долина"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb)::text,'sha256')),
 (9,9,1,1153,9,'https://assets.example.com/collections/9/items/1153.json','{"name": "Кристалл «Подземная заря»", "description": "Переливающийся кристалл с анимацией золотистых искр.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Редкий"}, {"trait_type": "Коллекция", "value": "Сокровища подземелий"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb,ref.digest(('{"name": "Кристалл «Подземная заря»", "description": "Переливающийся кристалл с анимацией золотистых искр.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Редкий"}, {"trait_type": "Коллекция", "value": "Сокровища подземелий"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb)::text,'sha256')),
 (10,10,1,1170,10,'https://assets.example.com/collections/10/items/1170.json','{"name": "Амулет «Уголёк надежды»", "description": "Обсидиановый амулет с тлеющей сердцевиной и бронзовой оправой.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Эпический"}, {"trait_type": "Коллекция", "value": "Дары подземного мира"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb,ref.digest(('{"name": "Амулет «Уголёк надежды»", "description": "Обсидиановый амулет с тлеющей сердцевиной и бронзовой оправой.", "language": "ru", "attributes": [{"trait_type": "Редкость", "value": "Эпический"}, {"trait_type": "Коллекция", "value": "Дары подземного мира"}, {"trait_type": "Сезон", "value": "Осень 2026"}], "demo": true, "integration": "Учебная связь с игрой; официальная NFT-интеграция не заявляется."}'::jsonb)::text,'sha256'));

SELECT setval(pg_get_serial_sequence('app.nft_asset','asset_id'),(SELECT max(asset_id) FROM app.nft_asset),true);

INSERT INTO app.game_asset(game_id,asset_id,item_type)
VALUES
 (1,1,'значок'),
 (2,2,'эмблема'),
 (3,3,'коллекционная фигурка'),
 (4,4,'головной убор'),
 (5,5,'цифровой плакат'),
 (6,6,'медальон'),
 (7,7,'одежда'),
 (8,8,'фон профиля'),
 (9,9,'кристалл'),
 (10,10,'амулет'),
 (1,2,'эмблема'),
 (2,1,'значок');

INSERT INTO app.listing(listing_id,asset_id,chain_id,seller_wallet_id,price,status,created_at) OVERRIDING SYSTEM VALUE
VALUES
 (1,1,1,1,'0.0185','open','2026-10-02T13:13:00+07:00'),
 (2,2,1,2,'0.042','open','2026-10-03T14:26:00+07:00'),
 (3,3,1,3,'0.0078','open','2026-10-04T15:39:00+07:00'),
 (4,4,1,4,'0.012','open','2026-10-05T16:52:00+07:00'),
 (5,5,1,5,'0.0095','open','2026-10-06T17:05:00+07:00'),
 (6,6,1,6,'0.085','open','2026-10-07T18:18:00+07:00'),
 (7,7,1,7,'0.063','open','2026-10-08T12:31:00+07:00'),
 (8,8,1,8,'0.0032','open','2026-10-09T13:44:00+07:00'),
 (9,9,1,9,'0.0064','cancelled','2026-10-10T14:57:00+07:00'),
 (10,10,1,10,'0.0275','cancelled','2026-10-11T15:10:00+07:00');

SELECT setval(pg_get_serial_sequence('app.listing','listing_id'),(SELECT max(listing_id) FROM app.listing),true);

INSERT INTO app.asset_transfer(transfer_id,asset_id,chain_id,from_wallet_id,to_wallet_id,tx_hash,log_index,block_number,transferred_at) OVERRIDING SYSTEM VALUE
VALUES
 (1,1,1,2,1,'0x8d99c675f1f55b094a856d953da27ec0e52d0d2c44d402353779c9afe82614c6',3,26007200,'2026-09-06T10:17:00+07:00'),
 (2,2,1,3,2,'0xaa28d88329e75a865d5ba00a348af82e30543368e0a699b9ce5b12fd7cd75654',6,26014400,'2026-09-07T11:34:00+07:00'),
 (3,3,1,4,3,'0x6989420ed47faee7280acfd3ee930b74470ada7be468ef5e5c9cf18e20bdeb87',2,26021600,'2026-09-08T12:51:00+07:00'),
 (4,4,1,5,4,'0x24643ec48eb3288f28ec948838b1b2a060072e3c9beed34ecf56669621df84e8',5,26028800,'2026-09-09T13:08:00+07:00'),
 (5,5,1,6,5,'0x7735199811b2c403e639ed6fa95caeec531197b2639f7356727e458e0c4f1596',1,26036000,'2026-09-10T14:25:00+07:00'),
 (6,6,1,7,6,'0x212e93c02bb8dc9be21879bff0c8c172e08e5e5330b83b1b3114372d85938241',4,26043200,'2026-09-11T15:42:00+07:00'),
 (7,7,1,8,7,'0xae47f74093a94636cce471ecdfaf57fd03e27e4540335607c6798ba7b5907bb9',0,26050400,'2026-09-12T16:59:00+07:00'),
 (8,8,1,9,8,'0x5657163c8179916e5a7e9c5127f4f34c76af0719080fcdd925e53801bf6fb755',3,26057600,'2026-09-13T09:16:00+07:00'),
 (9,9,1,10,9,'0x36ea3152af9bd8b7e0c5cbbbfd0976068a576f445fa1d65bed9409a041ade51d',6,26064800,'2026-09-14T10:33:00+07:00'),
 (10,10,1,1,10,'0xd32988472ed335e35722c363fabdae4f6cb7462fc228ebf88c64a60120366d2f',2,26072000,'2026-09-15T11:50:00+07:00');

SELECT setval(pg_get_serial_sequence('app.asset_transfer','transfer_id'),(SELECT max(transfer_id) FROM app.asset_transfer),true);

CREATE TABLE ref.segment (
    segment_id integer PRIMARY KEY,
    segment_code text NOT NULL UNIQUE,
    segment_name text NOT NULL
);
ALTER TABLE ref.segment OWNER TO app_owner;
INSERT INTO ref.segment(segment_id,segment_code,segment_name) VALUES
    (1, 'main', 'Основная площадка NFT'),
    (2, 'partner', 'Партнёрская площадка NFT');

DO $$
DECLARE
    table_name text;
BEGIN
    FOREACH table_name IN ARRAY ARRAY[
        'user_account', 'wallet', 'collection', 'nft_asset',
        'game_asset', 'asset_transfer', 'listing'
    ] LOOP
        EXECUTE format(
            'ALTER TABLE app.%I ADD COLUMN segment_id integer NOT NULL DEFAULT 1,
             ADD CONSTRAINT segment_fk FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id)',
            table_name
        );
    END LOOP;
END;
$$;

ALTER TABLE app.user_account
    ADD UNIQUE (segment_id, user_id),
    ADD UNIQUE (segment_id, user_id, db_principal);
ALTER TABLE app.wallet ADD UNIQUE (segment_id, wallet_id, chain_id);
ALTER TABLE app.collection ADD UNIQUE (segment_id, collection_id, chain_id);
ALTER TABLE app.nft_asset ADD UNIQUE (segment_id, asset_id), ADD UNIQUE (segment_id, asset_id, chain_id);

ALTER TABLE app.wallet ADD FOREIGN KEY (segment_id, user_id)
    REFERENCES app.user_account(segment_id, user_id);
ALTER TABLE app.collection ADD FOREIGN KEY (segment_id, creator_wallet_id, chain_id)
    REFERENCES app.wallet(segment_id, wallet_id, chain_id);
ALTER TABLE app.nft_asset
    ADD FOREIGN KEY (segment_id, collection_id, chain_id)
        REFERENCES app.collection(segment_id, collection_id, chain_id),
    ADD FOREIGN KEY (segment_id, owner_wallet_id, chain_id)
        REFERENCES app.wallet(segment_id, wallet_id, chain_id);
ALTER TABLE app.game_asset ADD FOREIGN KEY (segment_id, asset_id)
    REFERENCES app.nft_asset(segment_id, asset_id);
ALTER TABLE app.asset_transfer
    ADD FOREIGN KEY (segment_id, asset_id, chain_id)
        REFERENCES app.nft_asset(segment_id, asset_id, chain_id),
    ADD FOREIGN KEY (segment_id, from_wallet_id, chain_id)
        REFERENCES app.wallet(segment_id, wallet_id, chain_id),
    ADD FOREIGN KEY (segment_id, to_wallet_id, chain_id)
        REFERENCES app.wallet(segment_id, wallet_id, chain_id);
ALTER TABLE app.listing
    ADD FOREIGN KEY (segment_id, asset_id, chain_id)
        REFERENCES app.nft_asset(segment_id, asset_id, chain_id),
    ADD FOREIGN KEY (segment_id, seller_wallet_id, chain_id)
        REFERENCES app.wallet(segment_id, wallet_id, chain_id);

CREATE INDEX wallet_segment_user_idx ON app.wallet(segment_id, user_id);
CREATE INDEX collection_segment_creator_idx ON app.collection(segment_id, creator_wallet_id, chain_id);
CREATE INDEX nft_segment_owner_idx ON app.nft_asset(segment_id, owner_wallet_id, chain_id);
CREATE INDEX nft_segment_collection_idx ON app.nft_asset(segment_id, collection_id, chain_id);
CREATE INDEX game_asset_segment_asset_idx ON app.game_asset(segment_id, asset_id);
CREATE INDEX transfer_segment_asset_idx ON app.asset_transfer(segment_id, asset_id, chain_id);
CREATE INDEX transfer_segment_from_idx ON app.asset_transfer(segment_id, from_wallet_id, chain_id);
CREATE INDEX transfer_segment_to_idx ON app.asset_transfer(segment_id, to_wallet_id, chain_id);
CREATE INDEX listing_segment_asset_idx ON app.listing(segment_id, asset_id, chain_id);
CREATE INDEX listing_segment_seller_idx ON app.listing(segment_id, seller_wallet_id, chain_id);
CREATE INDEX listing_segment_status_price_idx ON app.listing(segment_id, status, price);

INSERT INTO app.user_account (segment_id, db_principal, display_name, email) VALUES
    (1, 'lab_security', 'lab3_security', 'lab3.security@example.com'),
    (2, 'lab_reader', 'lab3_partner_reader', 'lab3.partner.reader@example.com'),
    (2, 'lab_dml', 'lab3_partner_dml', 'lab3.partner.dml@example.com');

CREATE TABLE ref.segment_principal (
    login_role name PRIMARY KEY,
    segment_id integer NOT NULL REFERENCES ref.segment(segment_id),
    actor_id bigint NOT NULL,
    FOREIGN KEY (segment_id, actor_id, login_role)
        REFERENCES app.user_account(segment_id, user_id, db_principal)
);
ALTER TABLE ref.segment_principal OWNER TO app_owner;
REVOKE ALL ON ref.segment_principal FROM PUBLIC, app_reader, app_writer, dml_admin, auditor;
GRANT USAGE ON SCHEMA ref TO auditor;
GRANT SELECT ON ref.segment TO app_reader, app_writer, dml_admin, security_admin, auditor;

INSERT INTO ref.segment_principal (login_role, segment_id, actor_id)
SELECT db_principal, segment_id, user_id
FROM app.user_account
WHERE db_principal IN ('lab_alice', 'lab_bob', 'lab_reader', 'lab_dml', 'lab_security');

DO $$
DECLARE
    reader_wallet bigint;
    operator_wallet bigint;
    partner_collection bigint;
    partner_asset bigint;
    game bigint;
    attributes jsonb := '{"demo": true, "name": "Партнёрский предмет"}';
BEGIN
    INSERT INTO app.wallet(segment_id, user_id, chain_id, address, verified_at)
    SELECT 2, actor_id, 1, '0x' || repeat('b', 40), now()
    FROM ref.segment_principal WHERE login_role = 'lab_reader'
    RETURNING wallet_id INTO reader_wallet;

    INSERT INTO app.wallet(segment_id, user_id, chain_id, address, verified_at)
    SELECT 2, actor_id, 1, '0x' || repeat('c', 40), now()
    FROM ref.segment_principal WHERE login_role = 'lab_dml'
    RETURNING wallet_id INTO operator_wallet;

    INSERT INTO app.collection(segment_id, chain_id, contract_address, creator_wallet_id, collection_name)
    VALUES (2, 1, '0x' || repeat('d', 40), operator_wallet, 'Партнёрская коллекция')
    RETURNING collection_id INTO partner_collection;

    INSERT INTO app.nft_asset(segment_id, collection_id, chain_id, token_id,
                              owner_wallet_id, metadata_uri, metadata, metadata_sha256)
    VALUES (2, partner_collection, 1, 1, operator_wallet, 'https://assets.example.com/partner/1.json',
            attributes, ref.digest(attributes::text, 'sha256'))
    RETURNING asset_id INTO partner_asset;

    SELECT min(game_id) INTO game FROM ref.game;
    INSERT INTO app.game_asset(segment_id, game_id, asset_id, item_type)
    VALUES (2, game, partner_asset, 'значок');

    INSERT INTO app.asset_transfer(segment_id, asset_id, chain_id, from_wallet_id, to_wallet_id,
                                   tx_hash, log_index, block_number, transferred_at)
    VALUES (2, partner_asset, 1, reader_wallet, operator_wallet, '0x' || repeat('e', 64), 0, 1, now());

    INSERT INTO app.listing(segment_id, asset_id, chain_id, seller_wallet_id, price, status)
    VALUES (2, partner_asset, 1, operator_wallet, 0.01, 'cancelled');
END;
$$;

INSERT INTO app.listing(listing_id,asset_id,chain_id,seller_wallet_id,price,status,segment_id)
OVERRIDING SYSTEM VALUE VALUES (101,1,1,1,1,'cancelled',1),(102,1,1,1,2,'cancelled',1),(103,2,1,2,3,'cancelled',1);
SELECT setval('app.listing_listing_id_seq',103,true);
INSERT INTO app.listing(asset_id,chain_id,seller_wallet_id,price,status,segment_id)
SELECT l.asset_id,l.chain_id,l.seller_wallet_id,i/1000.0,'cancelled',2
FROM app.listing l CROSS JOIN generate_series(1,10000) i WHERE l.segment_id=2;
ALTER TABLE app.listing ADD CONSTRAINT price_finite CHECK(price<'Infinity'::numeric);
CREATE ROLE jit_executor NOLOGIN NOINHERIT NOBYPASSRLS;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA ref FROM PUBLIC;
GRANT EXECUTE ON FUNCTION ref.digest(text,text) TO app_owner,dml_admin;
GRANT USAGE ON SCHEMA app,ref TO app_reader,app_writer,auditor,dml_admin,security_admin,jit_executor,ddl_admin;
GRANT CREATE ON SCHEMA app,ref TO ddl_admin;
ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin REVOKE ALL ON TABLES FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE ddl_admin REVOKE ALL ON SEQUENCES FROM PUBLIC;
GRANT USAGE ON SCHEMA audit TO auditor,jit_executor;
GRANT USAGE ON SCHEMA stg TO jit_executor,security_admin;
GRANT SELECT ON ref.blockchain,ref.game TO app_reader,app_writer,auditor,dml_admin;
GRANT SELECT ON ref.segment TO jit_executor;
GRANT SELECT ON ref.segment_principal TO app_reader,app_writer,dml_admin,jit_executor,security_admin,auditor;
GRANT UPDATE(segment_id,actor_id) ON ref.segment_principal TO security_admin;
GRANT INSERT,DELETE ON ref.segment_principal TO security_admin;
ALTER TABLE ref.segment_principal ENABLE ROW LEVEL SECURITY;
ALTER TABLE ref.segment_principal FORCE ROW LEVEL SECURITY;
CREATE POLICY own_login ON ref.segment_principal FOR SELECT USING(login_role=session_user OR current_user IN ('auditor','security_admin'));
CREATE POLICY manage ON ref.segment_principal TO security_admin USING(true) WITH CHECK(true);

SET ROLE audit_owner;
CREATE TABLE audit.login_log(
 login_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 login_time timestamptz NOT NULL DEFAULT clock_timestamp(), username name NOT NULL,
 backend_pid int NOT NULL, client_ip inet);
CREATE TABLE audit.function_calls(
 call_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 call_time timestamptz NOT NULL DEFAULT clock_timestamp(), caller_role name NOT NULL,
 login_role name NOT NULL,function_name text NOT NULL,success boolean NOT NULL);
CREATE TABLE audit.temp_access_log(
 request_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 request_time timestamptz NOT NULL, caller_role name NOT NULL CHECK(caller_role='app_writer'),
 operation text NOT NULL CHECK(operation='delete_listing'), expires_at timestamptz NOT NULL,
 login_role name NOT NULL,backend_pid int NOT NULL,login_id bigint REFERENCES audit.login_log(login_id) NOT NULL,
 segment_id int NOT NULL,actor_id bigint NOT NULL,
 CHECK(expires_at-request_time BETWEEN interval '1 minute' AND interval '15 minutes'));
CREATE INDEX ttl_lookup ON audit.temp_access_log(login_role,backend_pid,login_id,request_id DESC);
CREATE TABLE audit.row_change_log(
 change_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 login_role name NOT NULL,table_name text NOT NULL,action text NOT NULL,old_data jsonb,new_data jsonb);
CREATE INDEX change_date ON audit.row_change_log(changed_at);
CREATE TABLE audit.row_change_log_archive(LIKE audit.row_change_log INCLUDING CONSTRAINTS,
 archived_at timestamptz NOT NULL DEFAULT clock_timestamp(), PRIMARY KEY(change_id));
CREATE TABLE stg.event_queue(kind text NOT NULL, role_name name, started timestamptz,
 until_ts timestamptz,seg int,actor bigint,ok boolean);
CREATE TABLE stg.archive_request(days_interval int CHECK(days_interval>=1));
CREATE FUNCTION audit.mask_row(t text,j jsonb) RETURNS jsonb LANGUAGE sql IMMUTABLE STRICT
SET search_path=pg_catalog,pg_temp AS $$
 SELECT jsonb_build_object('segment_id',j->'segment_id') ||
 CASE t WHEN 'listing' THEN jsonb_build_object('listing_id',j->'listing_id','price',j->'price','status',j->'status')
 WHEN 'wallet' THEN jsonb_build_object('wallet_id',j->'wallet_id','address','***')
 ELSE jsonb_build_object('user_id',j->'user_id','enabled',j->'enabled','email','***','display_name','***','db_principal','***') END
$$;
CREATE FUNCTION audit.capture_row_change() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,app,public,pg_temp AS $$
BEGIN
 INSERT INTO audit.row_change_log(login_role,table_name,action,old_data,new_data)
 VALUES(session_user,TG_TABLE_NAME,TG_OP,audit.mask_row(TG_TABLE_NAME,to_jsonb(OLD)),audit.mask_row(TG_TABLE_NAME,to_jsonb(NEW)));
 RETURN NULL;
END $$;
CREATE FUNCTION audit.route_event() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,app,public,pg_temp AS $$
BEGIN
 IF TG_TABLE_NAME='archive_request' THEN
  IF NEW.days_interval IS NULL OR NEW.days_interval<1 THEN RAISE EXCEPTION 'Invalid retention'; END IF;
  WITH moved AS (DELETE FROM audit.row_change_log WHERE changed_at<clock_timestamp()-make_interval(days=>NEW.days_interval)
    RETURNING change_id,changed_at,login_role,table_name,action,old_data,new_data)
  INSERT INTO audit.row_change_log_archive(change_id,changed_at,login_role,table_name,action,old_data,new_data)
  SELECT change_id,changed_at,login_role,table_name,action,old_data,new_data FROM moved;
  INSERT INTO audit.function_calls(caller_role,login_role,function_name,success) VALUES('security_admin',session_user,'backup_audit_logs',true);
  RETURN NULL;
 END IF;
 INSERT INTO audit.function_calls(caller_role,login_role,function_name,success) VALUES(NEW.role_name,session_user,NEW.kind,NEW.ok);
 IF NEW.kind='request_temp_privilege' AND NEW.ok THEN
  INSERT INTO audit.temp_access_log(request_time,caller_role,operation,expires_at,login_role,backend_pid,login_id,segment_id,actor_id)
  VALUES(NEW.started,NEW.role_name,'delete_listing',NEW.until_ts,session_user,pg_backend_pid(),(SELECT max(login_id) FROM audit.login_log WHERE backend_pid=pg_backend_pid() AND username=session_user),NEW.seg,NEW.actor);
 END IF;
 RETURN NULL;
END $$;
CREATE TRIGGER route BEFORE INSERT ON stg.event_queue FOR EACH ROW EXECUTE FUNCTION audit.route_event();
CREATE TRIGGER archive BEFORE INSERT ON stg.archive_request FOR EACH ROW EXECUTE FUNCTION audit.route_event();
GRANT INSERT ON stg.event_queue TO jit_executor;
GRANT INSERT ON stg.archive_request TO security_admin;
GRANT SELECT(login_id,backend_pid,username) ON audit.login_log TO jit_executor;
GRANT SELECT ON audit.temp_access_log TO jit_executor;
RESET ROLE;
CREATE FUNCTION audit.on_login() RETURNS event_trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,app,public,pg_temp AS $$
BEGIN
 IF NOT pg_is_in_recovery() AND current_setting('transaction_read_only')='off' THEN
 INSERT INTO audit.login_log(username,backend_pid,client_ip)
 VALUES(session_user,pg_backend_pid(),network(set_masklen(inet_client_addr(),CASE family(inet_client_addr()) WHEN 4 THEN 24 ELSE 64 END)));
 END IF;
END $$;
ALTER FUNCTION audit.on_login() OWNER TO audit_owner;
CREATE EVENT TRIGGER login_capture ON login EXECUTE FUNCTION audit.on_login();
CREATE FUNCTION app.current_segment_id() RETURNS int LANGUAGE sql STABLE SECURITY INVOKER
SET search_path=pg_catalog,app,public,pg_temp AS $$
 SELECT segment_id FROM ref.segment_principal
 WHERE login_role=session_user AND segment_id::text=current_setting('app.segment_id',true)
 AND actor_id::text=current_setting('app.actor_id',true)
$$;
CREATE FUNCTION app.set_session_ctx(p_segment_id int,p_actor_id bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,app,public,pg_temp SET row_security=on AS $$
DECLARE r name:=current_setting('role');
BEGIN
 IF r NOT IN ('app_writer','app_reader','dml_admin') OR NOT EXISTS(
 SELECT 1 FROM ref.segment_principal WHERE login_role=session_user AND segment_id=p_segment_id AND actor_id=p_actor_id)
 THEN RAISE EXCEPTION 'Invalid session context' USING ERRCODE='42501'; END IF;
 PERFORM set_config('app.segment_id',p_segment_id::text,false),set_config('app.actor_id',p_actor_id::text,false);
 INSERT INTO stg.event_queue(kind,role_name,ok) VALUES('set_session_ctx',r,true);
END $$;
CREATE FUNCTION app.request_temp_privilege(operation_name text,duration_min int) RETURNS timestamptz
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,app,public,pg_temp SET row_security=on AS $$
DECLARE s int:=app.current_segment_id(); t timestamptz:=clock_timestamp(); expiry timestamptz;
BEGIN
 IF current_setting('role') IS DISTINCT FROM 'app_writer' OR NOT pg_has_role(session_user,'app_writer','MEMBER')
 OR operation_name IS DISTINCT FROM 'delete_listing' OR s IS NULL
 OR duration_min IS NULL OR duration_min NOT BETWEEN 1 AND 15 THEN
 RAISE EXCEPTION 'JIT: operation or duration denied' USING ERRCODE='42501'; END IF;
 expiry:=t+make_interval(mins=>duration_min);
 INSERT INTO stg.event_queue(kind,role_name,started,until_ts,seg,actor,ok)
 VALUES('request_temp_privilege','app_writer',t,expiry,s,current_setting('app.actor_id')::bigint,true);
 PERFORM set_config('app.temp_privilege_until',expiry::text,false);
 RETURN expiry;
END $$;
CREATE FUNCTION app.delete_listing_secure(p_segment_id int,p_listing_id bigint) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,app,public,pg_temp SET row_security=on AS $$
DECLARE expiry timestamptz; removed boolean;
BEGIN
 IF current_setting('role') IS DISTINCT FROM 'app_writer' OR p_segment_id IS NULL
 OR app.current_segment_id() IS DISTINCT FROM p_segment_id THEN
 RAISE EXCEPTION 'JIT: scope denied' USING ERRCODE='42501'; END IF;
 SELECT expires_at INTO expiry FROM audit.temp_access_log
 WHERE login_role=session_user AND backend_pid=pg_backend_pid() AND login_id=(SELECT max(login_id) FROM audit.login_log WHERE backend_pid=pg_backend_pid() AND username=session_user)
 AND actor_id=current_setting('app.actor_id')::bigint AND segment_id=p_segment_id
 AND operation='delete_listing' AND caller_role='app_writer' ORDER BY request_id DESC LIMIT 1;
 IF expiry IS NULL OR expiry<=clock_timestamp() OR expiry::text IS DISTINCT FROM current_setting('app.temp_privilege_until',true)
 THEN RAISE EXCEPTION 'JIT: missing or expired privilege' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM app.listing WHERE segment_id=p_segment_id AND listing_id=p_listing_id AND status='cancelled' FOR UPDATE;
 IF clock_timestamp()>=expiry THEN RAISE EXCEPTION 'JIT: expired after lock' USING ERRCODE='42501'; END IF;
 DELETE FROM app.listing WHERE segment_id=p_segment_id AND listing_id=p_listing_id AND status='cancelled' AND clock_timestamp()<expiry;
 removed:=FOUND;
 INSERT INTO stg.event_queue(kind,role_name,ok) VALUES('delete_listing_secure','app_writer',removed);
 RETURN removed;
END $$;
ALTER FUNCTION app.set_session_ctx(int,bigint) OWNER TO jit_executor;
ALTER FUNCTION app.request_temp_privilege(text,int) OWNER TO jit_executor;
ALTER FUNCTION app.delete_listing_secure(int,bigint) OWNER TO jit_executor;
CREATE FUNCTION app.backup_audit_logs(days_interval int DEFAULT 30) RETURNS void LANGUAGE sql SECURITY INVOKER
SET search_path=pg_catalog,app,public,pg_temp AS $$
 INSERT INTO stg.archive_request(days_interval) VALUES($1)
$$;
GRANT EXECUTE ON FUNCTION app.backup_audit_logs(int) TO security_admin;
GRANT EXECUTE ON FUNCTION app.current_segment_id() TO app_reader,app_writer,dml_admin,jit_executor,app_owner,auditor;
GRANT EXECUTE ON FUNCTION app.set_session_ctx(int,bigint) TO app_reader,app_writer,dml_admin;
GRANT EXECUTE ON FUNCTION app.request_temp_privilege(text,int),app.delete_listing_secure(int,bigint) TO app_writer;
GRANT SELECT ON app.wallet,app.nft_asset TO jit_executor;
GRANT SELECT(wallet_id,user_id,segment_id,chain_id) ON app.wallet TO app_writer;
GRANT SELECT,DELETE,UPDATE(status) ON app.listing TO jit_executor;
GRANT SELECT,INSERT(asset_id,chain_id,seller_wallet_id,price,status,segment_id),UPDATE(price,status) ON app.listing TO app_writer;
GRANT SELECT,UPDATE(price) ON app.listing TO dml_admin;
GRANT SELECT,UPDATE(email) ON app.user_account TO app_writer;
DO $$
DECLARE t text;
BEGIN
 FOREACH t IN ARRAY ARRAY['user_account','wallet','collection','nft_asset','game_asset','asset_transfer','listing'] LOOP
 EXECUTE format('ALTER TABLE app.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('ALTER TABLE app.%I FORCE ROW LEVEL SECURITY',t);
 EXECUTE format('ALTER TABLE app.%I ALTER COLUMN segment_id SET DEFAULT app.current_segment_id()',t);
 EXECUTE format('GRANT SELECT ON app.%I TO auditor',t);
 EXECUTE format('CREATE POLICY read_scope ON app.%I FOR SELECT USING(current_user=''auditor'' OR segment_id=(SELECT app.current_segment_id()))',t);
 EXECUTE format('CREATE POLICY add_scope ON app.%I FOR INSERT WITH CHECK(segment_id=(SELECT app.current_segment_id()))',t);
 EXECUTE format('CREATE POLICY edit_scope ON app.%I FOR UPDATE USING(segment_id=(SELECT app.current_segment_id())) WITH CHECK(segment_id=(SELECT app.current_segment_id()))',t);
 EXECUTE format('CREATE POLICY del_scope ON app.%I FOR DELETE TO jit_executor USING(segment_id=(SELECT app.current_segment_id()))',t);
 IF t IN ('user_account','wallet','listing') THEN
 EXECUTE format('CREATE TRIGGER capture AFTER INSERT OR UPDATE OR DELETE ON app.%I FOR EACH ROW EXECUTE FUNCTION audit.capture_row_change()',t);
 ELSE
 EXECUTE format('GRANT SELECT ON app.%I TO app_reader,app_writer,dml_admin',t);
 END IF;
 END LOOP;
END $$;
CREATE POLICY actor_account ON app.user_account AS RESTRICTIVE TO app_writer USING(user_id::text=current_setting('app.actor_id',true));
CREATE POLICY actor_wallet ON app.wallet AS RESTRICTIVE TO app_writer,jit_executor USING(user_id::text=current_setting('app.actor_id',true));
CREATE POLICY own_listing ON app.listing AS RESTRICTIVE TO app_writer,jit_executor
 USING(seller_wallet_id IN (SELECT wallet_id FROM app.wallet))
 WITH CHECK(seller_wallet_id IN (SELECT wallet_id FROM app.wallet) AND EXISTS
 (SELECT 1 FROM app.nft_asset n WHERE n.asset_id=listing.asset_id AND n.owner_wallet_id=listing.seller_wallet_id));
CREATE POLICY cancelled_only ON app.listing AS RESTRICTIVE FOR DELETE TO jit_executor USING(status='cancelled');
SET ROLE app_owner;
CREATE VIEW app.listing_work WITH(security_invoker=true,security_barrier=true) AS
 SELECT listing_id,chain_id,price,status FROM app.listing WHERE status='open' WITH CASCADED CHECK OPTION;
CREATE VIEW app.listing_report WITH(security_barrier=true) AS
 SELECT chain_id,status,count(*) AS listing_count,sum(price) AS total_price FROM app.listing
 GROUP BY chain_id,status HAVING count(*)>=3;
GRANT SELECT,UPDATE(price,status) ON app.listing_work TO app_writer;
GRANT SELECT ON app.listing_report TO app_reader;
RESET ROLE;
UPDATE app.user_account SET email=email WHERE user_id=1;
UPDATE audit.row_change_log SET changed_at=clock_timestamp()-interval '45 days';
ANALYZE app.listing;
COMMENT ON FUNCTION app.request_temp_privilege(text,int) IS 'Сеансная выдача права удаления на 1–15 минут';
COMMENT ON FUNCTION app.delete_listing_secure(int,bigint) IS 'Удаление отменённого объявления своего кошелька с проверкой TTL';
COMMENT ON FUNCTION app.set_session_ctx(int,bigint) IS 'Сверка сегмента и субъекта с привязкой логина';
COMMENT ON FUNCTION app.backup_audit_logs(int) IS 'Порог хранения в днях';
COMMENT ON VIEW app.listing_work IS 'Открытые объявления продавца';
COMMENT ON VIEW app.listing_report IS 'Группы от трёх объявлений в сегменте';
DO $$ DECLARE obj regclass; BEGIN
 FOR obj IN SELECT c.oid::regclass FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
 WHERE n.nspname IN ('ref','app','audit','stg') AND c.relkind='r' LOOP
 EXECUTE format('COMMENT ON TABLE %s IS %L',obj,'NFT. '||obj::text);
 END LOOP;
END $$;

COMMENT ON TABLE ref.blockchain IS 'Сети блокчейна';
COMMENT ON COLUMN ref.blockchain.chain_id IS 'Public — Идентификатор сети EVM';
COMMENT ON COLUMN ref.blockchain.chain_name IS 'Public — Название сети';
COMMENT ON COLUMN ref.blockchain.native_symbol IS 'Public — Символ нативной валюты';
COMMENT ON TABLE ref.game IS 'Блокчейн-игры';
COMMENT ON COLUMN ref.game.game_id IS 'Public — Идентификатор игры';
COMMENT ON COLUMN ref.game.game_name IS 'Public — Название игры';
COMMENT ON COLUMN ref.game.publisher IS 'Public — Издатель игры';
COMMENT ON TABLE app.user_account IS 'Учетные записи и персональные данные';
COMMENT ON COLUMN app.user_account.user_id IS 'Confidential — Внутренний идентификатор пользователя';
COMMENT ON COLUMN app.user_account.db_principal IS 'Restricted — Привязка к логин-роли PostgreSQL';
COMMENT ON COLUMN app.user_account.display_name IS 'Internal — Псевдоним учетной записи';
COMMENT ON COLUMN app.user_account.email IS 'Restricted — Адрес электронной почты — PII';
COMMENT ON COLUMN app.user_account.enabled IS 'Internal — Признак допуска учетной записи';
COMMENT ON COLUMN app.user_account.created_at IS 'Confidential — Время регистрации пользователя';
COMMENT ON TABLE app.wallet IS 'Верифицированные публичные адреса кошельков';
COMMENT ON COLUMN app.wallet.wallet_id IS 'Public — Идентификатор кошелька';
COMMENT ON COLUMN app.wallet.user_id IS 'Restricted — Связь публичного кошелька с пользователем';
COMMENT ON COLUMN app.wallet.chain_id IS 'Public — Сеть адреса';
COMMENT ON COLUMN app.wallet.address IS 'Public — Нормализованный EVM-адрес в нижнем регистре';
COMMENT ON COLUMN app.wallet.verified_at IS 'Confidential — Время подтверждения владения адресом';
COMMENT ON TABLE app.collection IS 'Коллекции NFT в смарт-контрактах';
COMMENT ON COLUMN app.collection.collection_id IS 'Public — Идентификатор коллекции';
COMMENT ON COLUMN app.collection.chain_id IS 'Public — Сеть контракта';
COMMENT ON COLUMN app.collection.contract_address IS 'Public — Публичный адрес контракта';
COMMENT ON COLUMN app.collection.creator_wallet_id IS 'Public — Кошелек создателя в той же сети';
COMMENT ON COLUMN app.collection.collection_name IS 'Public — Название коллекции';
COMMENT ON TABLE app.nft_asset IS 'NFT и проверяемые метаданные';
COMMENT ON COLUMN app.nft_asset.asset_id IS 'Public — Идентификатор актива';
COMMENT ON COLUMN app.nft_asset.collection_id IS 'Public — Коллекция NFT';
COMMENT ON COLUMN app.nft_asset.chain_id IS 'Public — Сеть NFT';
COMMENT ON COLUMN app.nft_asset.token_id IS 'Public — Номер токена uint256';
COMMENT ON COLUMN app.nft_asset.owner_wallet_id IS 'Public — Текущий владелец по снимку индексатора';
COMMENT ON COLUMN app.nft_asset.metadata_uri IS 'Public — Ссылка на опубликованные метаданные';
COMMENT ON COLUMN app.nft_asset.metadata IS 'Public — JSON без персональных данных';
COMMENT ON COLUMN app.nft_asset.metadata_sha256 IS 'Public — SHA-256 представления metadata::text';
COMMENT ON TABLE app.game_asset IS 'Совместимость NFT с играми — связь M:N';
COMMENT ON COLUMN app.game_asset.game_id IS 'Public — Игра';
COMMENT ON COLUMN app.game_asset.asset_id IS 'Public — NFT';
COMMENT ON COLUMN app.game_asset.item_type IS 'Public — Тип игрового предмета';
COMMENT ON TABLE app.listing IS 'Публичные объявления о продаже';
COMMENT ON COLUMN app.listing.listing_id IS 'Public — Идентификатор объявления';
COMMENT ON COLUMN app.listing.asset_id IS 'Public — Выставленный NFT';
COMMENT ON COLUMN app.listing.chain_id IS 'Public — Сеть и валюта расчета';
COMMENT ON COLUMN app.listing.seller_wallet_id IS 'Public — Публичный кошелек продавца';
COMMENT ON COLUMN app.listing.price IS 'Public — Публичная цена в нативной валюте сети';
COMMENT ON COLUMN app.listing.status IS 'Public — Состояние open или cancelled';
COMMENT ON COLUMN app.listing.created_at IS 'Public — Время публикации объявления';
COMMENT ON TABLE app.asset_transfer IS 'История подтвержденных событий перевода';
COMMENT ON COLUMN app.asset_transfer.transfer_id IS 'Public — Идентификатор записи перевода';
COMMENT ON COLUMN app.asset_transfer.asset_id IS 'Public — Переведенный NFT';
COMMENT ON COLUMN app.asset_transfer.chain_id IS 'Public — Сеть транзакции';
COMMENT ON COLUMN app.asset_transfer.from_wallet_id IS 'Public — Кошелек отправителя';
COMMENT ON COLUMN app.asset_transfer.to_wallet_id IS 'Public — Кошелек получателя';
COMMENT ON COLUMN app.asset_transfer.tx_hash IS 'Public — Хеш опубликованной транзакции';
COMMENT ON COLUMN app.asset_transfer.log_index IS 'Public — Индекс события в транзакции';
COMMENT ON COLUMN app.asset_transfer.block_number IS 'Public — Номер подтвержденного блока';
COMMENT ON COLUMN app.asset_transfer.transferred_at IS 'Public — Время события в блокчейне';
COMMENT ON TABLE ref.segment IS 'Площадки NFT';
COMMENT ON TABLE ref.segment_principal IS 'Защищённое соответствие учётной записи, площадки и субъекта';
COMMENT ON TABLE audit.login_log IS 'Регистрация входов в доступную для записи базу';
COMMENT ON TABLE audit.temp_access_log IS 'Подтверждённые интервалы JIT';
COMMENT ON TABLE audit.function_calls IS 'Результаты завершённых вызовов';
COMMENT ON TABLE audit.row_change_log IS 'Маскированные снимки строк';
COMMENT ON TABLE audit.row_change_log_archive IS 'История за пределами рабочего периода';
CREATE INDEX login_pid ON audit.login_log(backend_pid,username,login_id DESC);
COMMIT;
