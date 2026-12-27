using System.Windows;
using System.Windows.Controls;

namespace Lcc.App;

/// Bookmarks: Run starts one in the run box, where it goes on in the background, with Stop
/// on its row while it runs. Only a program that needs a real terminal opens one.
sealed partial class Panel
{
    void DrawBookmarks()
    {
        var list = model.Settings.Value.Bookmarks;
        bookmarks.Visibility = list.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        var offers = list.Select(item => (Item: item, Offer: BookmarkRuns.Offer(item, model.RunBox))).ToList();
        Draw(bookmarks, $"{Folds}|{asking}|{string.Join(';', offers.Select(entry => $"{entry.Item}|{entry.Offer.Way}|{entry.Offer.Run?.Id}"))}", () => Section(bookmarks, "Bookmarks", list.Count.ToString(), () =>
        {
            foreach (var (item, offer) in offers) bookmarks.Children.Add(BookmarkRow(item, offer));
        }));
    }

    UIElement BookmarkRow(Bookmark item, BookmarkOffer offer)
    {
        var command = Redact.OneLine(item.Command);
        var place = Folders.Short(item.Folder);
        bool running = offer.Way == BookmarkWay.Running;
        UIElement lead = running
            ? new Border { Width = 8, Height = 8, CornerRadius = new CornerRadius(4), Background = Ui.Green }
            : Ui.Icon("\uE735", offer.Way == BookmarkWay.CopyOnly ? Ui.Quiet : Ui.Blue, 12);
        var title = Ui.Text(item.Name ?? command, 12, mono: item.Name is null);
        UIElement? atRest = offer.Way switch
        {
            BookmarkWay.Running => Ui.Text("Running", 11, Ui.Green),
            BookmarkWay.CopyOnly => Ui.Badge("Copy only", Ui.Amber, offer.Why!),
            BookmarkWay.InTerminal => Ui.Icon("\uE756", Ui.Quiet, 11),
            _ => null,
        };
        var key = $"delete bookmark {item.Command}\n{item.Folder}";
        var actions = new List<UIElement>();
        if (asking == key)
            actions.Add(Ui.Action("Delete it?", $"Delete the bookmark {command} now", () => { if (Confirmed) { asking = null; model.DeleteBookmark(item); } }, "\uE74D", Ui.Red));
        else
        {
            switch (offer.Way)
            {
                case BookmarkWay.Running:
                    actions.Add(Ui.IconButton("\uE8A4", $"Show the output of {command}", () => run.Reveal(offer.Run!.Id)));
                    actions.Add(Ui.IconButton("\uE71A", $"Stop {command} and everything it started", () => model.RunBox.Stop(offer.Run!), Ui.Red));
                    break;
                case BookmarkWay.Here:
                    actions.Add(Ui.IconButton("\uE768", $"Run {command} here, in {place}. It goes on when the panel closes.", () => RunBookmark(item), Ui.Green));
                    actions.Add(Ui.IconButton("\uE756", $"Run {command} in a new terminal window", () => model.RunInTerminal(item.Command, item.Folder)));
                    break;
                case BookmarkWay.InTerminal:
                    actions.Add(Ui.IconButton("\uE756", $"Run {command} in a new terminal window: {offer.Why}", () => RunBookmark(item), Ui.Green));
                    break;
            }
            if (offer.Way != BookmarkWay.CopyOnly) actions.Add(Ui.IconButton("\uE70F", $"Put {command} in the run box, to change it first", () => run.Open(item.Command, item.Folder)));
            actions.Add(Ui.IconButton("\uE8C8", $"Copy {command}", () => Copy(item.Command)));
            if (!running) actions.Add(Ui.IconButton("\uE74D", $"Delete the bookmark {command}", () => Ask(key)));
        }
        var row = Ui.Row(lead, 26, title, item.Name is null ? place : $"{command} · {place}", asking == key ? null : atRest, [.. actions]);
        row.ToolTip = offer.Way == BookmarkWay.CopyOnly ? $"{item.Command}\n{offer.Why}" : item.Command;
        return row;
    }

    /// In the run box, whose row shows its output; the keyboard stays where it is.
    void RunBookmark(Bookmark item)
    {
        if (model.RunBookmark(item) is { } started) run.Reveal(started.Id);
        else if (model.RunBox.Refused is not null) run.Reveal(Guid.Empty);
    }
}
