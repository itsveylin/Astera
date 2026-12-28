CREATE TABLE public.loans (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  person_name text NOT NULL,
  original_amount numeric NOT NULL CHECK (original_amount > 0),
  lent_at date NOT NULL DEFAULT CURRENT_DATE,
  purpose text NOT NULL,
  expected_repayment_at date,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX loans_user_lent_at_idx ON public.loans (user_id, lent_at DESC, id);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.loans TO authenticated;
GRANT ALL ON public.loans TO service_role;
ALTER TABLE public.loans ENABLE ROW LEVEL SECURITY;
CREATE POLICY loans_select_own ON public.loans FOR SELECT TO authenticated USING (user_id = (select auth.uid()));
CREATE POLICY loans_insert_own ON public.loans FOR INSERT TO authenticated WITH CHECK (user_id = (select auth.uid()));
CREATE POLICY loans_update_own ON public.loans FOR UPDATE TO authenticated USING (user_id = (select auth.uid())) WITH CHECK (user_id = (select auth.uid()));
CREATE POLICY loans_delete_own ON public.loans FOR DELETE TO authenticated USING (user_id = (select auth.uid()));

CREATE TABLE public.loan_repayments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  loan_id uuid NOT NULL REFERENCES public.loans(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  amount numeric NOT NULL CHECK (amount > 0),
  repaid_at date NOT NULL DEFAULT CURRENT_DATE,
  notes text,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX loan_repayments_loan_id_idx ON public.loan_repayments (loan_id, repaid_at DESC, id);
CREATE INDEX loan_repayments_user_id_idx ON public.loan_repayments (user_id);
GRANT SELECT, INSERT, DELETE ON public.loan_repayments TO authenticated;
GRANT ALL ON public.loan_repayments TO service_role;
ALTER TABLE public.loan_repayments ENABLE ROW LEVEL SECURITY;
CREATE POLICY loan_repayments_select_own ON public.loan_repayments FOR SELECT TO authenticated
  USING (user_id = (select auth.uid()) AND EXISTS (
    SELECT 1 FROM public.loans l WHERE l.id = loan_id AND l.user_id = (select auth.uid())
  ));
CREATE POLICY loan_repayments_insert_own ON public.loan_repayments FOR INSERT TO authenticated
  WITH CHECK (user_id = (select auth.uid()) AND EXISTS (
    SELECT 1 FROM public.loans l WHERE l.id = loan_id AND l.user_id = (select auth.uid())
  ));
CREATE POLICY loan_repayments_delete_own ON public.loan_repayments FOR DELETE TO authenticated
  USING (user_id = (select auth.uid()) AND EXISTS (
    SELECT 1 FROM public.loans l WHERE l.id = loan_id AND l.user_id = (select auth.uid())
  ));

CREATE OR REPLACE FUNCTION public.validate_loan_repayment()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  loan_owner uuid;
  loan_amount numeric;
  already_repaid numeric;
BEGIN
  SELECT user_id, original_amount
    INTO loan_owner, loan_amount
    FROM public.loans
    WHERE id = NEW.loan_id
    FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Loan not found';
  END IF;
  IF NEW.user_id <> loan_owner THEN
    RAISE EXCEPTION 'Repayment owner must match loan owner';
  END IF;

  SELECT COALESCE(SUM(amount), 0)
    INTO already_repaid
    FROM public.loan_repayments
    WHERE loan_id = NEW.loan_id;

  IF already_repaid + NEW.amount > loan_amount THEN
    RAISE EXCEPTION 'Repayment exceeds the outstanding loan balance';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.validate_loan_repayment() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER validate_loan_repayment_before_insert
  BEFORE INSERT ON public.loan_repayments
  FOR EACH ROW EXECUTE FUNCTION public.validate_loan_repayment();

CREATE OR REPLACE FUNCTION public.validate_loan_amount_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  already_repaid numeric;
BEGIN
  IF NEW.original_amount < OLD.original_amount THEN
    SELECT COALESCE(SUM(amount), 0)
      INTO already_repaid
      FROM public.loan_repayments
      WHERE loan_id = OLD.id;
    IF NEW.original_amount < already_repaid THEN
      RAISE EXCEPTION 'Loan amount cannot be less than the amount already repaid';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.validate_loan_amount_update() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER validate_loan_amount_before_update
  BEFORE UPDATE OF original_amount ON public.loans
  FOR EACH ROW EXECUTE FUNCTION public.validate_loan_amount_update();
