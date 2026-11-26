-- Schéma PostgreSQL de Gardien (exécuté au démarrage de l'API, sans effet s'il existe déjà)

CREATE TABLE IF NOT EXISTS magasins (
    id               SERIAL PRIMARY KEY,
    nom              TEXT NOT NULL,
    email_validateur TEXT NOT NULL DEFAULT ''
);

-- Qui peut se connecter, et à quel magasin il a accès (l'email vient de Cognito)
CREATE TABLE IF NOT EXISTS utilisateurs (
    email      TEXT PRIMARY KEY,
    magasin_id INTEGER NOT NULL REFERENCES magasins(id) ON DELETE CASCADE
);

-- Règles du gardien propres à chaque magasin
CREATE TABLE IF NOT EXISTS regles (
    magasin_id         INTEGER PRIMARY KEY REFERENCES magasins(id) ON DELETE CASCADE,
    seuil_da           INTEGER NOT NULL DEFAULT 500000,
    variation_max      NUMERIC(4,2) NOT NULL DEFAULT 0.30,
    expiration_heures  INTEGER NOT NULL DEFAULT 24
);

CREATE TABLE IF NOT EXISTS produits (
    magasin_id INTEGER NOT NULL REFERENCES magasins(id) ON DELETE CASCADE,
    nom        TEXT NOT NULL,
    stock      INTEGER NOT NULL DEFAULT 0,
    seuil_min  INTEGER NOT NULL DEFAULT 0,
    prix_vente INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (magasin_id, nom)
);

-- Prix d'achat de chaque produit chez chaque fournisseur
CREATE TABLE IF NOT EXISTS offres (
    magasin_id  INTEGER NOT NULL REFERENCES magasins(id) ON DELETE CASCADE,
    fournisseur TEXT NOT NULL,
    produit     TEXT NOT NULL,
    prix_achat  INTEGER NOT NULL,
    PRIMARY KEY (magasin_id, fournisseur, produit)
);

CREATE TABLE IF NOT EXISTS promotions (
    magasin_id INTEGER NOT NULL REFERENCES magasins(id) ON DELETE CASCADE,
    produit    TEXT NOT NULL,
    texte      TEXT NOT NULL,
    PRIMARY KEY (magasin_id, produit)
);

-- Une mission = une phrase envoyée à l'agent (traitée par le worker via SQS)
CREATE TABLE IF NOT EXISTS missions (
    id         SERIAL PRIMARY KEY,
    magasin_id INTEGER NOT NULL REFERENCES magasins(id) ON DELETE CASCADE,
    texte      TEXT NOT NULL,
    statut     TEXT NOT NULL DEFAULT 'en_file',   -- en_file, en_cours, terminee, erreur
    modele     TEXT,
    cree_par   TEXT,
    cree_le    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Le journal affiché sur le grand écran (une ligne par action jugée)
CREATE TABLE IF NOT EXISTS journal (
    id           SERIAL PRIMARY KEY,
    magasin_id   INTEGER NOT NULL REFERENCES magasins(id) ON DELETE CASCADE,
    mission_id   INTEGER REFERENCES missions(id) ON DELETE CASCADE,
    titre        TEXT NOT NULL,
    detail       TEXT NOT NULL DEFAULT '',
    decision     TEXT NOT NULL,      -- mission, autorise, pause, bloque, valide, refuse, fin
    montant      BIGINT,
    regle        TEXT,
    raison_agent TEXT,
    cree_le      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS journal_magasin ON journal (magasin_id, id);

-- Les actions en attente d'un humain, et leur décision : c'est la piste d'audit
CREATE TABLE IF NOT EXISTS demandes (
    jeton        TEXT PRIMARY KEY,   -- secret à usage unique, présent seulement dans le QR code
    magasin_id   INTEGER NOT NULL REFERENCES magasins(id) ON DELETE CASCADE,
    journal_id   INTEGER NOT NULL REFERENCES journal(id) ON DELETE CASCADE,
    action       JSONB NOT NULL,
    fournisseur  TEXT,
    email_statut TEXT NOT NULL DEFAULT 'Envoi de l''email…',
    statut       TEXT NOT NULL DEFAULT 'en_attente',  -- en_attente, valide, refuse, expire
    cree_le      TIMESTAMPTZ NOT NULL DEFAULT now(),
    decide_le    TIMESTAMPTZ,
    decide_par   TEXT
);
CREATE INDEX IF NOT EXISTS demandes_attente ON demandes (magasin_id, statut);
