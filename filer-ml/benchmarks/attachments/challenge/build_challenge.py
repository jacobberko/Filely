"""Build the Filely fictional attachment challenge. Run with Python 3.10+."""
import hashlib
import json
from pathlib import Path

# Each block has a folder, an email, the intended document and three alternatives.
# The first column of each document line is a fictional filename.
FAMILIES = """
Community garden
I've attached our rota so you can check who's watering the beds next weekend.
Summer shifts.xlsx|Saturday and Sunday irrigation duty. East beds, Priya. West beds, Luis. Check hoses before leaving.
Garden watering tips.pdf|Water beds deeply on hot mornings. Adjust drip lines before a weekend away.
Summer tasks.xlsx|Saturday and Sunday harvest team. Wash and sort vegetables before the market.
Irrigation quote.pdf|Estimate for installation of automatic watering system in six raised beds.

North Pier
Can you send the version of our lease that both sides signed? The bank needs it by Friday.
Unit 14 executed.pdf|Commercial tenancy agreement for North Pier unit 14. Owner and tenant signatures verified April 9.
Unit 14 redline.docx|Proposed lease terms for North Pier. Bank guarantee clause pending review by both sides.
Lease renewal checklist.pdf|Ask both sides for signed copies and update the bank with new lease dates.
Guarantor executed.pdf|Personal guarantee for North Pier, countersigned by bank officer and guarantor.

Volunteer intake
Here's the blank application you can fill out in Word before our first shift.
Join the crew.docx|Volunteer registration. Your details, emergency contact and availability. Type your answers in the boxes.
Join the crew.pdf|Volunteer registration. Your details, emergency contact and availability. Print and return to desk.
Completed application.docx|Sample volunteer application filled out by staff. Name, Riley Stone. First shift, April 12.
Getting started.docx|On your first shift bring a filled application form and check in at the volunteer desk.

Riverside Relay
I'm sending the map that shows where to hand off the baton along the river.
Course B.png|Riverside relay course. Exchange zones 1, 2 and 3 marked with arrows. Start at boat ramp.
Course A.png|Individual riverside 5K map. Start and finish at the boathouse. Water stations marked.
Baton handoff rules.pdf|Pass within the painted lines. Officials will review any illegal handoff after the race.
River parking map.pdf|Race day parking. Shuttle stops for runners along the river and accessible spectator entrances.

Design studio
Could you pass along the transparent PNG of our logo for the dark background?
Brandmark white.png|White symbol on an alpha layer for charcoal and navy surfaces.
Brandmark navy.png|Navy logo with transparent background for light surfaces and cream packaging.
Brandmark white.jpg|White logo flattened on dark background for social media previews.
Logo guide.pdf|Choose the transparent PNG for digital work. Examples on dark and light backgrounds.

Westbrook School
Here's the quiz on fractions for the students to take home. Please print one per kid.
Math 6 take home.pdf|Name and date. Show your work. Add one half and one quarter, then simplify each fraction.
Math 6 solutions.pdf|Teacher key to the take home fractions quiz. 1. Three quarters. 2. One sixth.
Fractions lesson.pdf|In class activity. Cut paper strips into fractions and have students compare their results.
Geometry quiz.pdf|Take home quiz. Name each angle and label the triangles. Return by Wednesday.

Harbor Hotel
Attached is the receipt that shows we paid for both nights at the hotel.
Folio 508.pdf|Harbor Hotel. Two nights, room 508. Card payment received in full. Balance due 0.00.
Harbor confirmation.pdf|Two nights at Harbor Hotel. Pay at arrival. This confirmation is not a receipt.
Expense claim.xlsx|Team hotel reimbursement. Attach a paid receipt for both nights before submitting.
Cafe receipt.pdf|Harbor Hotel lobby cafe. Lunch for two guests paid by card.

Apiary
The deck from our beekeeping workshop is attached. You're welcome to edit the slides for your club.
Hive basics.pptx|Beekeeping for beginners. Workshop slides on inspecting frames, spotting the queen and protecting a colony.
Hive basics.pdf|Beekeeping for beginners. Workshop slides on inspecting frames, spotting the queen and protecting a colony.
Workshop handout.docx|Beekeeping workshop checklist and local club contact information. Print for participants.
Club update.pptx|Monthly club meeting slides. Treasurer report, next workshop dates and membership vote.

Oakline Transit
Could you share the Sunday departure times for the bus to the airport?
Route 8B.pdf|Airport express, weekends and public holidays. Departures from downtown every hour on the hour.
Route 8A.pdf|Airport bus departure times from downtown. Monday to Friday only. First trip at 5 am.
Route 8C.pdf|Sunday return service from airport arrivals to downtown. First departure at 7 am.
Airport fares.xlsx|Airport bus fares. Single, return and Sunday discounted group tickets.

Orchard survey
I've included the raw responses from the apple tasting so you can run your own analysis.
Export 02.csv|Panelist ID, apple variety, sweetness score, texture score, comments. 001, Gala, 5, 3, crisp.
Apple tasting analysis.pdf|Summary of tasting responses. Average sweetness and texture across all apple varieties.
Panel questionnaire.docx|Apple tasting survey. Rate sweetness and texture on a scale of one to five.
Export 01.csv|Orchard visitor feedback responses. Visitor ID, check-in experience, tour guide rating.

Lighthouse Theatre
Sending the seating chart with the wheelchair spaces marked for tomorrow's show.
House plan.pdf|Lighthouse auditorium. Rows A through P. Accessible seating bays and companion chairs marked in blue.
Seating sales.xlsx|Seating chart inventory for tomorrow's show. Tickets sold and remaining per price band.
Access guide.pdf|Wheelchair spaces must be reserved at the box office. Arrive thirty minutes before the show.
Stage plan.pdf|Overhead chart of stage entrance, orchestra pit, curtains and lighting positions.

Inkwell
Here's the copy of our article with the editor's comments still in it.
Story 7 annotated.docx|City birds at dawn. Margin note from editor, please verify the nesting dates before publication.
Story 7 clean.docx|City birds at dawn. Final article ready for publication, all comments resolved.
Editor notes.pdf|Editorial meeting minutes. Send a copy of the article with comments to the author.
Story 7 layout.pdf|Print proof of the article, city birds at dawn. Final page numbers and photo captions.

Neighborhood fundraiser
I attached the spreadsheet breaking down how much we raised from each sponsor.
Pledges received.xlsx|Sponsor name, gift received, payment date. Meadow Supply, 650. Pines Bakery, 250.
Sponsor tiers.xlsx|Sponsor level, suggested contribution and benefits. Bronze 250, silver 500, gold 1000.
Fundraiser report.pdf|We raised 4200 from sponsors in total. Thanks to everyone who made the event possible.
Event costs.xlsx|Supplier name, amount paid, expense category. Stage rental and catering fees.

Field lab
Can you send me the notebook that plots the lake temperature readings over time?
Lake trends.ipynb|Load hourly probe data and plot water temperature by timestamp using a rolling mean.
Lake trends.png|Lake temperature readings over time. Hourly observations with seven day moving average.
Logger dump.csv|Timestamp, lake depth, water temperature, battery voltage.
Lake depths.ipynb|Notebook for mapping the lake bed. Plot probe coordinates and depth contours.

Moss Cafe
Here’s the spring menu with the prices we’re actually charging now. The old one was off by a dollar.
Spring approved.pdf|Moss Cafe current spring menu. Updated prices effective immediately. Pea soup 7, berry tart 5.
Spring draft.pdf|Spring menu, old prices under review. Pea soup 6, berry tart 4. Do not distribute.
Spring costing.xlsx|Ingredient cost per dish and proposed prices for the spring menu. Increase by one dollar suggested.
Winter approved.pdf|Moss Cafe winter menu. Final prices for soups and hot drinks through February.

Summit 12
I've attached the speaker bios for the people on our climate panel so you can introduce them.
Session C profiles.docx|Climate panelists. Nia studies coastal flooding. Omar runs an urban forest program. Short introductions.
Session C run sheet.docx|Climate panel. Introduce the speakers, allow opening statements and reserve time for audience questions.
Summit bios.pdf|Keynote speaker biographies. Urban transport and affordable housing. Main stage speakers only.
Session D profiles.docx|Education panel speaker bios. Reading specialist and district superintendent.

Bridge repair
Mind sending the photo of the crack before they patched it?
East span 01.jpg|Inspection image. Open fracture visible beside the east bridge joint prior to maintenance.
East span 02.jpg|Inspection image. Fresh concrete patch covering the crack on the east bridge joint after repairs.
Crack assessment.pdf|Measurements taken before the bridge crew patched the crack. Further inspection recommended.
West span 01.jpg|Bridge inspection image. Rust on handrail before painting work began.

Pilot launch
I've attached the list of customers who opted out of the beta. Please take them off the mailing list.
Exclusions.csv|Customer ID, beta refusal date, reason. Accounts that declined participation in early access.
Beta roster.csv|List of customers who opted in to the beta mailing list. Registration date and account ID.
Invite copy.docx|Would you like to join the beta? You can opt out of the mailing list at any time.
Suppression report.pdf|Weekly count of customers who opted out of beta invitations by region. No individual details.

Greenway
The invoice for the bike racks is attached. You'll see the balance we still owe at the bottom.
GW 302.pdf|Tax invoice. Six steel bicycle stands delivered. Deposit credited. Remaining payment due in 30 days.
GW 302 quote.pdf|Proposed cost of six bike racks. Estimate valid for 30 days. Subject to availability.
GW 302 receipt.pdf|Receipt for advance deposit on bike racks. Payment received by card.
GW 303.pdf|Tax invoice for path lighting. Outstanding balance due on delivery.

Frost Hollow
Here's the packing list for the overnight hike. Check what to bring if it rains.
Trail essentials.pdf|Two day trek gear checklist. Pack a waterproof shell, dry socks, sleeping pad and headlamp.
Rain plan.pdf|Overnight hike route changes if it rains. Meet at the lower trailhead and avoid creek crossings.
Day hike list.pdf|Packing list for a short walk. Bring water, a rain jacket and snacks. Return before lunch.
Cabin inventory.xlsx|Equipment available at the overnight shelter. Blankets, lanterns and spare rain boots.

Cardinal Robotics
I'm attaching the log from the run where the rover hit the wall.
Trial 17.txt|Telemetry. Front range dropped to zero. Bumper contact detected at barrier. Emergency stop.
Trial 18.txt|Telemetry. Rover turned away from wall at 30 cm. Run completed without contact.
Impact review.pdf|Why the rover hit the wall. Discussion of braking distance and suggested tests.
Bench log.txt|Lab bench run. Wall sensor unplugged. Wheels raised and rover stationary.

Maple Library
Could you forward the overdue notices in Spanish so I can print them at the front desk?
Avisos ES.pdf|Biblioteca Maple. Aviso de vencimiento. Por favor devuelva los libros atrasados al mostrador.
Notices EN.pdf|Maple Library overdue notices. Please return overdue books to the front desk.
Welcome ES.pdf|Bienvenidos a la biblioteca Maple. Horarios, servicios y registro de nuevos socios.
Front desk.docx|How to print overdue notices in English or Spanish. Select the appropriate language at checkout.

Oriole Media
Here's the script for the radio spot that only lasts fifteen seconds.
Morning cut B.docx|Radio commercial voiceover. Duration 0:15. Start your morning with Oriole.
Morning cut A.docx|Radio commercial script. Thirty seconds. Opening music, voiceover and closing jingle.
Video short.docx|Fifteen second video spot. Script and camera directions for vertical social placement.
Radio buys.xlsx|Radio spot reservation schedule. Fifteen and thirty second slots by station.

Quarry Hall
Attached is our backup floor plan for the wedding in case we have to move everything inside.
Wet weather.pdf|Indoor ceremony and reception layout. Ballroom seating, aisle and dance floor in the event of rain.
Courtyard.pdf|Outdoor wedding floor plan for clear weather. Ceremony seating in the courtyard.
Wedding checklist.docx|If it rains, move everything inside. Confirm the backup floor plan with the venue manager.
Ballroom lecture.pdf|Indoor floor plan for conference seating. Projector, stage and classroom tables.

Juniper Works
Can you send the April timesheet for the night crew? Payroll is closing soon.
04 PM.xlsx|April hours worked by overnight shift. Employee ID, clock in, clock out, overtime.
04 AM.xlsx|April timesheet for the morning crew. Regular hours and overtime for payroll.
03 PM.xlsx|March timesheet for the night crew. All overtime approved by payroll.
April schedule.xlsx|Proposed April roster for day and night crews. Planned shifts before leave requests.

Wildlife Trust
I attached the form parents need to sign before kids can join the bird walk.
Youth permission.pdf|Birdwatching excursion. I authorize my child to attend. Parent or guardian signature and date.
Bird walk flyer.pdf|Kids welcome on the morning bird walk. Parents must sign a form before joining.
Volunteer waiver.pdf|Adult trail leader consent form. Sign to confirm you have completed safety training.
Photo release.pdf|Permission to publish photographs of children in the Wildlife Trust newsletter. Parent signature.

Blue Oak
Here's the customer-facing writeup of the outage. Feel free to forward it to anyone affected.
Service bulletin.pdf|Public service update. We apologize for the interruption. All accounts are available again.
Incident report.pdf|Internal only. Outage root cause, customer impact and detailed server logs. Do not forward.
Response notes.docx|Staff talking points. Forward the customer-facing outage writeup to anyone affected.
Service bulletin draft.docx|Planned maintenance notice. Account access will be paused next Saturday for upgrades.

Pottery co-op
I've attached the firing schedule for the gas kiln so you can see when your mugs will be ready.
Kiln B calendar.xlsx|Gas kiln bookings. Loading day, firing date, cooling period and pickup time by batch.
Kiln A calendar.xlsx|Electric kiln firing schedule. Mugs and plates available for pickup on Tuesday.
Gas kiln guide.pdf|Gas kiln temperature settings and firing safety. Wait until the kiln cools before removing mugs.
Mug orders.xlsx|Customer orders, mug color, quantity and contact details. Firing dates pending.

Harvest Kitchen
Could you send the recipe scaled up for sixty guests? I want to double-check the quantities.
Lentil stew catering.pdf|Large batch lentil stew. Serves 60. Six kilograms of lentils and fifteen liters of stock.
Lentil stew home.pdf|Family recipe for lentil stew. Serves six. Ingredient quantities and cooking instructions.
Headcount.xlsx|Sixty guests confirmed for dinner. Four vegetarian meals and two gluten free requests.
Catering quote.pdf|Cost per person for lentil stew scaled up for sixty guests, including delivery.

Summit Fitness
Here is the cancellation confirmation for my gym membership. Can you make sure billing stops?
Account closure.pdf|Summit Fitness confirms your membership has ended. No further monthly charges are scheduled.
Cancellation request.docx|Please cancel my gym membership and stop billing. I would like written confirmation.
Membership terms.pdf|Cancellation policy. Billing continues until the gym sends confirmation of cancellation.
Pause confirmation.pdf|Your gym membership is on hold for two months. Billing will resume automatically.

Cedar Arts
I'm sending the editable budget for the mural project, with the grant money already factored in.
Wall revised.xlsx|Mural project budget. City grant received, 3000. Remaining cost after funding, 850.
Wall revised.pdf|Mural project budget. City grant received, 3000. Remaining cost after funding, 850.
Wall original.xlsx|Mural project budget without grant money. Total paint and labor costs, 3850.
Grant request.docx|Application for city arts funding. Attach an editable budget for the mural project.

Pinewood Tennis
Attached are the results from the doubles final, including the score of each set.
Court 3 recap.pdf|Championship match, pairs division. Red team beat blue team 6-3, 4-6, 7-5.
Court 1 recap.pdf|Singles final results. Winner took both sets with a score of 6-2, 6-4.
Doubles bracket.pdf|Doubles draw through the semifinals. Final scheduled at noon, score not available.
Doubles standings.xlsx|Season results for doubles teams. Match wins and losses only, no set scores.

Canal District
Here's the recording transcript with everyone's names removed for the public archive.
Interview deidentified.txt|Speaker A, we lived by the canal. Speaker B, tell me about the flood. Identifying details redacted.
Interview full.txt|Original recording transcript. Interviewer, Elise Park. Guest, Marco Finch. We lived by the canal.
Archive release.pdf|Participants agree to share the recording transcript with names removed for the public archive.
Interview summary.pdf|Anonymous summary of themes from canal district recordings. Housing, floods and recovery.

Nimbus Print
Can you send the proof for the back of the postcard? I need to check the mailing address.
Side B.pdf|Postcard reverse proof. Return address, postage box and recipient address lines.
Side A.pdf|Postcard front proof. Full bleed landscape photograph and campaign headline.
Mailing list.csv|Postcard mailing addresses. Recipient, street, unit, city and postal code.
Print specs.pdf|Postcard instructions. Check the mailing address and allow space for the stamp on the back.

City Choir
I attached the sheet music for the alto part of our closing song.
Finale A.pdf|Closing number. Alto vocal line in treble clef. Piano cue and lyrics.
Finale S.pdf|Closing song sheet music for soprano voices. Piano cue and lyrics.
Overture A.pdf|Alto part for the opening song. Sheet music and rehearsal markings.
Concert order.docx|Choir program. Opening and closing songs, alto soloist names and stage directions.

Fern Street
This is the estimate from the plumber for replacing the entire pipe, as opposed to just sealing the leak.
Option two.pdf|Plumbing quote. Remove damaged line and install a new copper pipe from valve to sink.
Option one.pdf|Plumber estimate to seal the leak with a temporary patch. Existing pipe remains in place.
Repair notes.txt|Ask the plumber for an estimate for replacing the entire pipe or just sealing the leak.
Option two invoice.pdf|Final invoice for completed pipe replacement. Paid in full by building manager.

Clearwater
I'm attaching the test results for the well water we collected after the storm.
Sample 42.pdf|Private well analysis. Collected the morning following heavy rainfall. Bacterial counts and nitrate levels.
Sample 41.pdf|Well water test results from the day before the storm. Baseline bacterial counts.
Sample 43.pdf|Stream water test results. Collected after the storm by the footbridge.
Sampling protocol.pdf|Instructions for collecting well water after a storm and sending samples to the test lab.

Seaside Books
Here's the list of titles that sold out at the fair so we can reorder.
Fair restock.csv|Book title, publisher, units remaining, suggested order. Paper Boats, Elm Press, 0, 12.
Fair sales.csv|All titles sold at the book fair. Book title, unit price, copies sold and revenue.
Reorder checklist.pdf|After the fair, list the titles that sold out and confirm quantities before ordering.
Warehouse restock.csv|Titles out of stock at the main warehouse before the fair. Book title and purchase order.

Elm Studio
Could you send over the headshot cropped into a square for my profile?
Portrait 03.png|Studio headshot. Square crop, 800 by 800 pixels. Centered face for avatar use.
Portrait 03 original.jpg|Original headshot, vertical composition, 3000 by 4500 pixels. Uncropped.
Profile banner.png|Wide profile header featuring the studio entrance. 1600 by 400 pixels.
Profile guide.pdf|Upload a headshot cropped into a square. Recommended profile image size is 800 pixels.

Fairview Market
I've attached the stall assignments so you can see which vendors will be next to you.
Saturday layout.xlsx|Market booth number, vendor name and neighboring booths. 16, Elm Bread, 15 and 17.
Vendor roster.xlsx|Approved Saturday market vendors. Contact names and products. Stall assignments pending.
Stall map.pdf|Market layout showing numbered stalls, entrances and restrooms. Vendor names omitted.
Vendor instructions.pdf|Check the stall assignments to find vendors next to you. Arrive before eight to unload.
"""


def build():
    corpus, cases = [], []
    for number, block in enumerate(FAMILIES.strip().split("\n\n"), 1):
        folder, query, *lines = block.splitlines()
        assert len(lines) == 4
        for index, line in enumerate(lines):
            name, text = line.split("|")
            file_id = "d" + hashlib.sha256(name.encode()).hexdigest()[:12]
            corpus.append(dict(id=file_id, name=name, extension=name.rsplit(".", 1)[1], folder=folder, text=text))
            if index == 0:
                cases.append(dict(id=f"q{number:02}", query=query, target=file_id))
    assert len(cases) == len(set(doc["folder"] for doc in corpus)) == 40
    assert len(set(doc["id"] for doc in corpus)) == len(corpus) == 160
    assert len(set(doc["name"].casefold() for doc in corpus)) == 160
    corpus.sort(key=lambda doc: doc["id"])
    for stem, data in [("corpus", corpus), ("cases", cases)]:
        path = Path(__file__).with_name(stem + ".json")
        path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    build()
