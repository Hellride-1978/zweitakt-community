-- ═══════════════════════════════════════════════════════════════════════════
--  PostGIS aus dem Schema "public" ins Schema "extensions" verschieben
--
--  Anlass: Supabase-Warnung "rls_disabled_in_public" für public.spatial_ref_sys.
--  Die Tabelle gehört supabase_admin, RLS lässt sich als postgres nicht
--  aktivieren, und anon/authenticated haben darauf INSERT/UPDATE/DELETE/TRUNCATE.
--  PostGIS 3.3 ist nicht verschiebbar (extrelocatable = false), daher:
--  Extension neu installieren, diesmal im Schema "extensions" (wird von der
--  Data-API nicht ausgeliefert).
--
--  STATUS: VORSCHLAG – NICHT AUSGEFÜHRT.
--
--  Geprüft am Live-Stand (nur Leseabfragen):
--    • Spalten vom Typ geometry/geography:   keine
--    • Views / Policies mit PostGIS-Bezug:   keine
--    • Abhängige Objekte außerhalb PostGIS:  nur Index profiles_geo_idx und
--                                            Funktion find_users_nearby()
--    • Schema "extensions" existiert (Owner postgres); search_path der Rolle
--      postgres enthält es bereits
--
--  VOR DEM AUSFÜHREN
--    1. Backup ziehen (Dashboard → Database → Backups).
--    2. Ruhigen Zeitpunkt wählen. Die Umkreissuche ist für die Dauer der
--       Transaktion (Sekunden) nicht nutzbar.
--    3. Als Rolle postgres im SQL-Editor ausführen.
--
--  VERHALTEN
--    • Alles in einer Transaktion: bei jedem Fehler wird nichts geändert.
--    • DROP EXTENSION läuft bewusst OHNE CASCADE. Hängt unerwartet noch etwas
--      daran, bricht die Migration ab, statt es still mitzulöschen.
--    • Fehlermeldung "permission denied" beim DROP/CREATE EXTENSION:
--      Dashboard → Database → Extensions → postgis deaktivieren und mit
--      Schema "extensions" wieder aktivieren, danach ab Schritt 3 weitermachen.
--
--  DANACH
--    • Umkreissuche auf /profiles bzw. Schrauber-Karte einmal testen.
--    • Supabase Security Advisor neu laden: spatial_ref_sys muss verschwunden sein.
-- ═══════════════════════════════════════════════════════════════════════════

BEGIN;

-- Für diese Transaktion: PostGIS-Funktionen/-Typen sollen aus "extensions" aufgelöst werden
SET LOCAL search_path = public, extensions;

-- 0. Schutz: nur ausführen, wenn PostGIS wirklich noch in public liegt
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
      FROM pg_extension e
      JOIN pg_namespace n ON n.oid = e.extnamespace
     WHERE e.extname = 'postgis' AND n.nspname = 'public'
  ) THEN
    RAISE EXCEPTION 'PostGIS liegt nicht im Schema public – Migration wird abgebrochen.';
  END IF;
END $$;

-- 1. Abhängiges Objekt entfernen (wird in Schritt 3 neu angelegt)
DROP INDEX IF EXISTS public.profiles_geo_idx;

-- 2. Extension entfernen (ohne CASCADE, siehe oben)
DROP EXTENSION postgis;

-- 3. Extension im Schema "extensions" neu installieren
CREATE EXTENSION postgis WITH SCHEMA extensions;

-- 4. Index neu anlegen (Definition identisch zu migration_geodata.sql)
CREATE INDEX profiles_geo_idx
  ON public.profiles USING GIST (
    CAST(ST_MakePoint(lng, lat) AS geography)
  )
  WHERE lat IS NOT NULL AND lng IS NOT NULL;

-- 5. Funktion: search_path um "extensions" erweitern.
--    ALTER statt CREATE OR REPLACE, damit die Execute-Rechte erhalten bleiben
--    (aktuell: postgres, authenticated, service_role).
ALTER FUNCTION public.find_users_nearby(DOUBLE PRECISION, DOUBLE PRECISION, DOUBLE PRECISION)
  SET search_path = public, extensions;

-- 6. Selbsttest – bei Fehlschlag wird die gesamte Transaktion zurückgerollt
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_class WHERE relname = 'spatial_ref_sys' AND relnamespace = 'public'::regnamespace) THEN
    RAISE EXCEPTION 'spatial_ref_sys liegt noch in public.';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_extension e JOIN pg_namespace n ON n.oid = e.extnamespace
     WHERE e.extname = 'postgis' AND n.nspname = 'extensions'
  ) THEN
    RAISE EXCEPTION 'PostGIS liegt nicht in extensions.';
  END IF;

  -- Funktion muss lauffähig sein (Berlin, 50 km)
  PERFORM * FROM public.find_users_nearby(52.52, 13.405, 50);

  -- Index muss existieren
  IF NOT EXISTS (SELECT 1 FROM pg_indexes WHERE indexname = 'profiles_geo_idx') THEN
    RAISE EXCEPTION 'profiles_geo_idx fehlt.';
  END IF;
END $$;

COMMIT;
