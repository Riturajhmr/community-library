
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
};

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }

  if (req.method !== "GET") {
    return new Response(
      JSON.stringify({ error: "Method not allowed. Use GET." }),
      {
        status: 405,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  }

  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL");
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");

    if (!supabaseUrl || !serviceKey) {
      throw new Error("Server configuration is incomplete");
    }

    const supabase = createClient(supabaseUrl, serviceKey);

    const { data, error } = await supabase
      .from("loans")
      .select("book_id, books!inner(title, author)");

    if (error) {
      console.error("Database query failed:", error.message);
      return new Response(
        JSON.stringify({ error: "Unable to fetch popular books." }),
        {
          status: 500,
          headers: { ...corsHeaders, "Content-Type": "application/json" },
        },
      );
    }

    const counts = new Map<
      string,
      { title: string; author: string; borrow_count: number }
    >();

    for (const loan of data ?? []) {
      const book = loan.books as unknown as {
        title: string;
        author: string;
      };

      const existing = counts.get(loan.book_id);

      if (existing) {
        existing.borrow_count++;
      } else {
        counts.set(loan.book_id, {
          title: book.title,
          author: book.author,
          borrow_count: 1,
        });
      }
    }

    const popularBooks = Array.from(counts.values())
      .sort(
        (a, b) =>
          b.borrow_count - a.borrow_count ||
          a.title.localeCompare(b.title),
      )
      .slice(0, 3);

    return new Response(JSON.stringify(popularBooks), {
      status: 200,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  } catch (error) {
    console.error("popular-books error:", error);

    return new Response(
      JSON.stringify({ error: "An unexpected server error occurred." }),
      {
        status: 500,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  }
});
